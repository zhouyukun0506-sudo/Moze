import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'core/moze_bridge.dart';
import 'workspace_scope.dart';
import 'core/moze_diagnostics_log.dart';
import 'workspace_switch.dart' show MozeSwitchTarget, MozeSwitchTargetState;

// ---------------------------------------------------------------------------
// File handoff history (506 items 27-30).
//
// Only the two directions that return a real receipt are recorded:
//   phoneToMac  -> uploadDesktopFile receipt (name + size saved on the Mac)
//   macToPhone  -> receiveCompanionFile receipt (name, size, sha256, duplicate)
//
// Stored data is metadata only: direction, workspace scope, peer device id and
// label, time, size, requested/saved names, result and (for Mac -> phone) the
// content digest. File bodies, local or peer paths, tickets, handles and
// credentials are never persisted.
// ---------------------------------------------------------------------------

const String mozeHandoffStorageKey = 'moze_handoff_v1';
const int mozeHandoffMaxRecords = 60;
const Duration mozeHandoffMaxAge = Duration(days: 30);
const int mozeHandoffMaxPending = 12;
const Duration mozeHandoffPendingMaxAge = Duration(days: 7);

final _scopeRe = RegExp(r'^(local|mac:[A-Za-z0-9_-]{1,80})$');
final _deviceRe = RegExp(r'^[A-Za-z0-9_-]{1,80}$');
final _recordIdRe = RegExp(r'^[a-z]_[0-9a-z]{8,48}$');
final _transferIdRe = RegExp(r'^tx_[0-9a-f]{16,40}$');
final _uploadIdRe = RegExp(r'^[A-Za-z0-9_-]{1,128}$');
final _shaRe = RegExp(r'^[a-f0-9]{64}$');
final _artifactRefRe = RegExp(r'^[A-Za-z0-9_.:-]{1,160}$');
final _unsafeChars =
    RegExp(r'[\x00-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069]');

bool mozeValidHandoffScope(Object? scope) =>
    scope is String && _scopeRe.hasMatch(scope);

bool mozeValidHandoffDeviceId(Object? id) =>
    id is String && _deviceRe.hasMatch(id);

bool mozeValidHandoffTransferId(Object? id) =>
    id is String && _transferIdRe.hasMatch(id);

bool mozeValidHandoffUploadId(Object? id) =>
    id is String && _uploadIdRe.hasMatch(id);

bool mozeValidHandoffArtifactRef(Object? ref) =>
    ref is String && _artifactRefRe.hasMatch(ref);

String? _cleanOptionalLabel(Object? raw) {
  if (raw == null) return null;
  if (raw is! String) return null;
  if (raw.isEmpty || raw.length > 80 || raw.trim() != raw) return null;
  if (_unsafeChars.hasMatch(raw)) return null;
  return raw;
}

/// A single safe file name (no separators, controls, bidi overrides or dots).
bool mozeValidHandoffName(Object? name) =>
    name is String &&
    name.isNotEmpty &&
    name.length <= 220 &&
    name.trim() == name &&
    !name.startsWith('.') &&
    utf8.encode(name).length <= 220 &&
    !RegExp(r'[/\\\x00-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069]')
        .hasMatch(name);

/// A receipt may add a collision number, never change the base name or type.
bool mozeSavedNameMatches(String requested, Object? saved) {
  if (saved == requested) return true;
  if (saved is! String) return false;
  final dot = requested.lastIndexOf('.');
  final stem = dot > 0 ? requested.substring(0, dot) : requested;
  final extension = requested.substring(stem.length);
  if (!saved.startsWith(stem) ||
      !saved.endsWith(extension) ||
      saved.length <= requested.length) {
    return false;
  }
  final number = saved.substring(stem.length, saved.length - extension.length);
  return RegExp(r'^ \([1-9][0-9]{0,2}\)$').hasMatch(number);
}

String mozeHandoffLabel(String? raw, String fallback) {
  final cleaned = (raw ?? '')
      .replaceAll(_unsafeChars, ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  // 40 runes is at most 80 UTF-16 code units, matching the stored limit.
  final safe = String.fromCharCodes(cleaned.runes.take(40));
  return safe.isEmpty ? fallback : safe;
}

String _newRecordId() {
  final now = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
  return 'h_${now.padLeft(9, '0')}${_hex(4)}';
}

/// A fresh local transfer identifier. It is not a native handle, path or
/// capability and cannot be used to access a file by itself.
String newHandoffTransferId() => 'tx_${_hex(12)}';

Random _makeRandom() {
  try {
    return Random.secure();
  } catch (_) {
    return Random();
  }
}

final _random = _makeRandom();
String _hex(int bytes) {
  final buffer = StringBuffer();
  for (var i = 0; i < bytes; i++) {
    buffer.write(_random.nextInt(256).toRadixString(16).padLeft(2, '0'));
  }
  return buffer.toString();
}

enum MozeHandoffDirection { phoneToMac, macToPhone }

extension MozeHandoffDirectionX on MozeHandoffDirection {
  String get wireName => name;

  /// Every recorded direction requires a real receipt from the target device.
  bool get supportsReceipt => true;

  String get folder => this == MozeHandoffDirection.phoneToMac
      ? 'Downloads/Moze'
      : 'imports';

  int get maxBytes => this == MozeHandoffDirection.phoneToMac
      ? 1024 * 1024 * 1024
      : 500 * 1024 * 1024;

  String label(bool zh) => switch (this) {
        MozeHandoffDirection.phoneToMac => zh ? '手机 → Mac' : 'Phone → Mac',
        MozeHandoffDirection.macToPhone => zh ? 'Mac → 手机' : 'Mac → Phone',
      };

  String targetLabel(bool zh) => switch (this) {
        MozeHandoffDirection.phoneToMac => zh ? '保存在 Mac' : 'Saved on Mac',
        MozeHandoffDirection.macToPhone => zh ? '保存在手机' : 'Saved on phone',
      };

  static MozeHandoffDirection? fromWire(Object? raw) => switch (raw) {
        'phoneToMac' => MozeHandoffDirection.phoneToMac,
        'macToPhone' => MozeHandoffDirection.macToPhone,
        _ => null,
      };
}

enum MozeHandoffResult { saved, duplicate, recovered }

extension MozeHandoffResultX on MozeHandoffResult {
  String get wireName => name;
  String label(bool zh) => switch (this) {
        MozeHandoffResult.saved => zh ? '已保存' : 'Saved',
        MozeHandoffResult.duplicate => zh ? '本机已有相同文件' : 'Already saved',
        MozeHandoffResult.recovered => zh ? '核实后确认已保存' : 'Verified after interruption',
      };
  static MozeHandoffResult? fromWire(Object? raw) => switch (raw) {
        'saved' => MozeHandoffResult.saved,
        'duplicate' => MozeHandoffResult.duplicate,
        'recovered' => MozeHandoffResult.recovered,
        _ => null,
      };
}

class MozeHandoffRecord {
  const MozeHandoffRecord({
    required this.id,
    required this.direction,
    required this.workspace,
    required this.deviceId,
    required this.deviceLabel,
    required this.atMs,
    required this.size,
    required this.requestedName,
    required this.savedName,
    this.sha256,
    this.transferId,
    this.uploadId,
    this.verifiedAtMs,
    this.artifactRef,
    this.sourceTask,
    this.sourceDevice,
    required this.result,
  });

  final String id;
  final MozeHandoffDirection direction;

  /// Phone workspace scope at the time of the handoff ('local' or 'mac:MACID').
  final String workspace;
  final String deviceId;
  final String deviceLabel;
  final int atMs;
  final int size;
  final String requestedName;
  final String savedName;

  /// Content digest reported by the owning device. Mac -> phone always has
  /// one from the receiver receipt; phone -> Mac may carry the Mac disk digest
  /// when the uploader returned it.
  final String? sha256;

  /// Local Dart transfer id ('tx_...') created before the transfer starts.
  /// Phone -> Mac links this to the Mac upload id; Mac -> phone links it to the
  /// receiver receipt. Old records may not have one.
  final String? transferId;

  /// Actual Mac-side upload id (DesktopUpload transfer id). Only meaningful
  /// for phone -> Mac; never reused for the opposite direction.
  final String? uploadId;

  /// Last time the saved file identity was verified on the owning device.
  final int? verifiedAtMs;

  /// Stable artifact reference from a task output. Only set when the task has
  /// a reliable transfer association; never inferred from a file name.
  final String? artifactRef;
  final String? sourceTask;
  final String? sourceDevice;

  final MozeHandoffResult result;

  String get folder => direction.folder;

  /// Whether this record has enough stable identity for automatic verification.
  bool get hasVerificationIdentity =>
      transferId != null ||
      (direction == MozeHandoffDirection.phoneToMac && uploadId != null);

  /// Compact record for observation only (direction, time, size, saved name,
  /// result, transfer identity and optional task metadata). Never includes
  /// content, paths, handles or credentials.
  Map<String, Object?> toRecord() => {
        'id': id,
        'dir': direction.wireName,
        'ws': workspace,
        'dev': deviceId,
        'label': deviceLabel,
        'at': atMs,
        'size': size,
        'from': requestedName,
        'saved': savedName,
        if (sha256 != null) 'sha': sha256,
        if (transferId != null) 'tx': transferId,
        if (uploadId != null) 'up': uploadId,
        if (verifiedAtMs != null) 'vf': verifiedAtMs,
        if (artifactRef != null) 'ref': artifactRef,
        if (sourceTask != null) 'task': sourceTask,
        if (sourceDevice != null) 'sdev': sourceDevice,
        'result': result.wireName,
      };

  static MozeHandoffRecord? fromRecord(Object? raw) {
    if (raw is! Map) return null;
    const allowed = {
      'id',
      'dir',
      'ws',
      'dev',
      'label',
      'at',
      'size',
      'from',
      'saved',
      'sha',
      'tx',
      'up',
      'vf',
      'ref',
      'task',
      'sdev',
      'result',
    };
    if (raw.keys.any((key) => !allowed.contains(key))) return null;
    final id = raw['id'];
    final direction = MozeHandoffDirectionX.fromWire(raw['dir']);
    final workspace = raw['ws'];
    final deviceId = raw['dev'];
    final label = raw['label'];
    final at = raw['at'];
    final size = raw['size'];
    final requested = raw['from'];
    final saved = raw['saved'];
    final sha = raw['sha'];
    final tx = raw['tx'];
    final uploadId = raw['up'];
    final verifiedAt = raw['vf'];
    final artifactRef = raw['ref'];
    final sourceTask = raw['task'];
    final sourceDevice = raw['sdev'];
    final result = MozeHandoffResultX.fromWire(raw['result']);
    if (id is! String || !_recordIdRe.hasMatch(id)) return null;
    if (direction == null || result == null) return null;
    if (!mozeValidHandoffScope(workspace)) return null;
    if (!mozeValidHandoffDeviceId(deviceId)) return null;
    if (label is! String ||
        label.isEmpty ||
        label.length > 80 ||
        label.trim() != label ||
        _unsafeChars.hasMatch(label)) {
      return null;
    }
    if (at is! int || at <= 0 || at > 8640000000000000) return null;
    if (size is! int || size < 0 || size > direction.maxBytes) return null;
    if (!mozeValidHandoffName(requested) || !mozeValidHandoffName(saved)) {
      return null;
    }
    if (!mozeSavedNameMatches(requested as String, saved)) return null;
    if (tx != null && !mozeValidHandoffTransferId(tx)) return null;
    if (uploadId != null) {
      // Only phone -> Mac has a Mac-side upload id; never reuse it backwards.
      if (direction != MozeHandoffDirection.phoneToMac ||
          !mozeValidHandoffUploadId(uploadId)) {
        return null;
      }
    }
    if (verifiedAt != null &&
        (verifiedAt is! int ||
            verifiedAt <= 0 ||
            verifiedAt > 8640000000000000)) {
      return null;
    }
    if (artifactRef != null && !mozeValidHandoffArtifactRef(artifactRef)) {
      return null;
    }
    if (sourceTask != null && _cleanOptionalLabel(sourceTask) == null) {
      return null;
    }
    if (sourceDevice != null && _cleanOptionalLabel(sourceDevice) == null) {
      return null;
    }
    if (direction == MozeHandoffDirection.macToPhone) {
      if (sha is! String || !_shaRe.hasMatch(sha)) return null;
    } else if (sha != null) {
      if (sha is! String || !_shaRe.hasMatch(sha)) return null;
    }
    if (result == MozeHandoffResult.duplicate &&
        direction != MozeHandoffDirection.macToPhone) {
      return null;
    }
    return MozeHandoffRecord(
      id: id,
      direction: direction,
      workspace: workspace as String,
      deviceId: deviceId,
      deviceLabel: label,
      atMs: at,
      size: size,
      requestedName: requested,
      savedName: saved as String,
      sha256: sha as String?,
      transferId: tx as String?,
      uploadId: uploadId as String?,
      verifiedAtMs: verifiedAt as int?,
      artifactRef: artifactRef as String?,
      sourceTask: sourceTask as String?,
      sourceDevice: sourceDevice as String?,
      result: result,
    );
  }
}

enum MozePendingState { unconfirmed, needsReselect }

extension MozePendingStateX on MozePendingState {
  String get wireName => switch (this) {
        MozePendingState.unconfirmed => 'unconfirmed',
        MozePendingState.needsReselect => 'needs_reselect',
      };
  String label(bool zh) => switch (this) {
        MozePendingState.unconfirmed =>
          zh ? '结果待核实' : 'Result not confirmed',
        MozePendingState.needsReselect =>
          zh ? '原文件权限已失效 · 请重新选择' : 'File access expired · choose the file again',
      };
  static MozePendingState? fromWire(Object? raw) => switch (raw) {
        'unconfirmed' => MozePendingState.unconfirmed,
        'needs_reselect' => MozePendingState.needsReselect,
        _ => null,
      };
}

/// An interrupted or unconfirmed transfer kept so the person can verify it by
/// its original transfer id after a network drop or process exit.
class MozePendingHandoff {
  const MozePendingHandoff({
    required this.id,
    required this.direction,
    required this.workspace,
    required this.deviceId,
    required this.deviceLabel,
    required this.requestedName,
    this.size,
    required this.atMs,
    this.state = MozePendingState.unconfirmed,
  });

  final String id;
  final MozeHandoffDirection direction;
  final String workspace;
  final String deviceId;
  final String deviceLabel;
  final String requestedName;
  final int? size;
  final int atMs;
  final MozePendingState state;

  Map<String, Object?> toRecord() => {
        'id': id,
        'dir': direction.wireName,
        'ws': workspace,
        'dev': deviceId,
        'label': deviceLabel,
        'name': requestedName,
        if (size != null) 'size': size,
        'at': atMs,
        'state': state.wireName,
      };

  static MozePendingHandoff? fromRecord(Object? raw) {
    if (raw is! Map) return null;
    const allowed = {
      'id',
      'dir',
      'ws',
      'dev',
      'label',
      'name',
      'size',
      'at',
      'state'
    };
    if (raw.keys.any((key) => !allowed.contains(key))) return null;
    final id = raw['id'];
    final direction = MozeHandoffDirectionX.fromWire(raw['dir']);
    final workspace = raw['ws'];
    final deviceId = raw['dev'];
    final label = raw['label'];
    final name = raw['name'];
    final size = raw['size'];
    final at = raw['at'];
    final state = MozePendingStateX.fromWire(raw['state']);
    if (id is! String || !_transferIdRe.hasMatch(id)) return null;
    if (direction == null || state == null) return null;
    if (!mozeValidHandoffScope(workspace)) return null;
    if (!mozeValidHandoffDeviceId(deviceId)) return null;
    if (label is! String ||
        label.isEmpty ||
        label.length > 80 ||
        label.trim() != label ||
        _unsafeChars.hasMatch(label)) {
      return null;
    }
    if (!mozeValidHandoffName(name)) return null;
    if (size != null &&
        (size is! int || size < 0 || size > direction.maxBytes)) {
      return null;
    }
    if (at is! int || at <= 0 || at > 8640000000000000) return null;
    return MozePendingHandoff(
      id: id,
      direction: direction,
      workspace: workspace as String,
      deviceId: deviceId,
      deviceLabel: label,
      requestedName: name as String,
      size: size as int?,
      atMs: at,
      state: state,
    );
  }

  MozePendingHandoff withState(MozePendingState next) => MozePendingHandoff(
        id: id,
        direction: direction,
        workspace: workspace,
        deviceId: deviceId,
        deviceLabel: deviceLabel,
        requestedName: requestedName,
        size: size,
        atMs: atMs,
        state: next,
      );
}

class MozeHandoffDeviceFacet {
  const MozeHandoffDeviceFacet({
    required this.id,
    required this.label,
    required this.count,
  });
  final String id;
  final String label;
  final int count;
}

class MozeHandoffWorkspaceFacet {
  const MozeHandoffWorkspaceFacet({required this.scope, required this.count});
  final String scope;
  final int count;
}

/// Metadata-only handoff ledger backed by the existing local widget-state
/// channel. Clearing records never touches files on either device.
class MozeHandoffLedger extends ChangeNotifier {
  MozeHandoffLedger._();

  // One ledger per isolate. Async platform-channel continuations can resume in
  // a different Zone than the caller, so zone-keyed instances would split
  // bookkeeping between the transfer UI and the rest of the app.
  static final MozeHandoffLedger _instance = MozeHandoffLedger._();

  static MozeHandoffLedger get instance => _instance;

  /// Injectable clock for retention tests.
  static DateTime Function() clock = DateTime.now;

  static void resetForTesting() {
    _instance._records.clear();
    _instance._pending.clear();
    _instance._active.clear();
    _instance._loaded = false;
    _instance._loading = null;
    _instance._writing = null;
    clock = DateTime.now;
  }

  final _records = <String, MozeHandoffRecord>{};
  final _pending = <String, MozePendingHandoff>{};
  final _active = <Object>{};
  bool _loaded = false;
  Future<void>? _loading;
  Future<void>? _writing;

  String get storageKey => mozeHandoffStorageKey;

  /// In-memory count of transfers currently running in this process. Included
  /// in the workspace switch preview and handled separately from history.
  int get activeTransfers => _active.length;

  Object beginActiveTransfer() {
    final token = Object();
    _active.add(token);
    notifyListeners();
    return token;
  }

  void endActiveTransfer(Object token) {
    if (_active.remove(token)) notifyListeners();
  }

  Future<void> ensureLoaded() {
    if (_loaded) return Future<void>.value();
    return _loading ??= _load();
  }

  Future<void> _load() async {
    try {
      final raw = await mozeFrontendChannel.invokeMapMethod<String, Object?>(
        'getWidgetState',
        {'key': storageKey},
      );
      if (raw == null || raw.isEmpty) return;
      if (raw['v'] != 1) return;
      final rows = raw['records'];
      final pendingRows = raw['pending'];
      final parsed = <String, MozeHandoffRecord>{};
      final parsedPending = <String, MozePendingHandoff>{};
      if (rows is List) {
        for (final row in rows.take(mozeHandoffMaxRecords * 2)) {
          final record = MozeHandoffRecord.fromRecord(row);
          if (record != null) parsed[record.id] = record;
        }
      }
      if (pendingRows is List) {
        for (final row in pendingRows.take(mozeHandoffMaxPending * 2)) {
          final pending = MozePendingHandoff.fromRecord(row);
          if (pending != null) parsedPending[pending.id] = pending;
        }
      }
      // Entries created in memory before loading finished stay authoritative.
      for (final entry in _records.entries) {
        parsed[entry.key] = entry.value;
      }
      for (final entry in _pending.entries) {
        parsedPending[entry.key] = entry.value;
      }
      _records
        ..clear()
        ..addAll(parsed);
      _pending
        ..clear()
        ..addAll(parsedPending);
      _prune();
      notifyListeners();
    } catch (e, st) {
          // Missing plugin or malformed state: keep in-memory records only.
          mozeLog.warn('handoff_history', 'caught exception in handoff_history.notifyListeners', e, st);
        } finally {
      _loaded = true;
      _loading = null;
    }
  }

  void _prune() {
    final now = clock().millisecondsSinceEpoch;
    _records.removeWhere((_, record) => now - record.atMs > mozeHandoffMaxAge.inMilliseconds);
    if (_records.length > mozeHandoffMaxRecords) {
      final ordered = _records.values.toList()
        ..sort((a, b) => a.atMs.compareTo(b.atMs));
      final drop = ordered.take(ordered.length - mozeHandoffMaxRecords);
      for (final record in drop) {
        _records.remove(record.id);
      }
    }
    _pending.removeWhere(
        (_, pending) => now - pending.atMs > mozeHandoffPendingMaxAge.inMilliseconds);
    if (_pending.length > mozeHandoffMaxPending) {
      final ordered = _pending.values.toList()
        ..sort((a, b) => a.atMs.compareTo(b.atMs));
      final drop = ordered.take(ordered.length - mozeHandoffMaxPending);
      for (final pending in drop) {
        _pending.remove(pending.id);
      }
    }
  }

  Map<String, Object?> toState() => {
        'v': 1,
        'records': [for (final record in _records.values) record.toRecord()],
        'pending': [for (final pending in _pending.values) pending.toRecord()],
      };

  Future<void> _persist() {
    final state = toState();
    final previous = _writing;
    Future<void> task() async {
      if (previous != null) {
        try {
          await previous;
        } catch (e, st) {
          mozeLog.warn('handoff_history', 'caught exception in handoff_history.task', e, st);
        }
      }
      try {
        await mozeFrontendChannel.invokeMethod<void>(
          'saveWidgetState',
          {'key': storageKey, 'state': state},
        ).timeout(const Duration(seconds: 5));
      } catch (e, st) {
          // Best-effort local persistence; never fail a real transfer receipt.
          mozeLog.warn('handoff_history', 'caught exception in handoff_history.Duration', e, st);
        }
    }

    final next = task();
    _writing = next;
    return next.whenComplete(() {
      if (identical(_writing, next)) _writing = null;
    });
  }

  List<MozeHandoffRecord> get records {
    final rows = _records.values.toList()
      ..sort((a, b) {
        final byTime = b.atMs.compareTo(a.atMs);
        return byTime != 0 ? byTime : b.id.compareTo(a.id);
      });
    return List.unmodifiable(rows);
  }

  List<MozePendingHandoff> get pending {
    final rows = _pending.values.toList()
      ..sort((a, b) {
        final byTime = b.atMs.compareTo(a.atMs);
        return byTime != 0 ? byTime : b.id.compareTo(a.id);
      });
    return List.unmodifiable(rows);
  }

  MozeHandoffRecord? recordById(String id) => _records[id];
  MozePendingHandoff? pendingFor(String id) => _pending[id];

  List<MozeHandoffRecord> filtered({String? deviceId, String? workspace}) =>
      List.unmodifiable(records.where((record) =>
          (deviceId == null || record.deviceId == deviceId) &&
          (workspace == null || record.workspace == workspace)));

  List<MozePendingHandoff> pendingFiltered(
          {String? deviceId, String? workspace}) =>
      List.unmodifiable(pending.where((row) =>
          (deviceId == null || row.deviceId == deviceId) &&
          (workspace == null || row.workspace == workspace)));

  List<MozeHandoffDeviceFacet> deviceFacets({String? workspace}) {
    final labels = <String, String>{};
    final counts = <String, int>{};
    for (final record in _records.values) {
      if (workspace != null && record.workspace != workspace) continue;
      counts[record.deviceId] = (counts[record.deviceId] ?? 0) + 1;
      labels[record.deviceId] = record.deviceLabel;
    }
    for (final row in _pending.values) {
      if (workspace != null && row.workspace != workspace) continue;
      counts[row.deviceId] = (counts[row.deviceId] ?? 0) + 1;
      labels[row.deviceId] = row.deviceLabel;
    }
    final ids = counts.keys.toList()..sort();
    return [
      for (final id in ids)
        MozeHandoffDeviceFacet(
            id: id, label: labels[id] ?? id, count: counts[id] ?? 0),
    ];
  }

  List<MozeHandoffWorkspaceFacet> workspaceFacets({String? deviceId}) {
    final counts = <String, int>{};
    for (final record in _records.values) {
      if (deviceId != null && record.deviceId != deviceId) continue;
      counts[record.workspace] = (counts[record.workspace] ?? 0) + 1;
    }
    for (final row in _pending.values) {
      if (deviceId != null && row.deviceId != deviceId) continue;
      counts[row.workspace] = (counts[row.workspace] ?? 0) + 1;
    }
    final scopes = counts.keys.toList()..sort();
    return [
      for (final scope in scopes)
        MozeHandoffWorkspaceFacet(scope: scope, count: counts[scope] ?? 0),
    ];
  }

  MozeHandoffRecord? _buildRecord({
    required String id,
    required MozeHandoffDirection direction,
    required String workspace,
    required String deviceId,
    required String? deviceLabel,
    required String requestedName,
    required String? savedName,
    required int size,
    required String? sha256,
    required bool duplicate,
    required bool recovered,
    required int atMs,
    int? expectedSize,
    String? transferId,
    String? uploadId,
    int? verifiedAtMs,
    String? artifactRef,
    String? sourceTask,
    String? sourceDevice,
  }) {
    if (!mozeValidHandoffScope(workspace)) return null;
    if (!mozeValidHandoffDeviceId(deviceId)) return null;
    if (!mozeValidHandoffName(requestedName) || !mozeValidHandoffName(savedName)) {
      return null;
    }
    if (!mozeSavedNameMatches(requestedName, savedName)) return null;
    if (size < 0 || size > direction.maxBytes) return null;
    if (expectedSize != null && expectedSize != size) return null;
    if (atMs <= 0 || atMs > 8640000000000000) return null;
    if (transferId != null && !mozeValidHandoffTransferId(transferId)) {
      return null;
    }
    if (uploadId != null) {
      if (direction != MozeHandoffDirection.phoneToMac ||
          !mozeValidHandoffUploadId(uploadId)) {
        return null;
      }
    }
    if (verifiedAtMs != null &&
        (verifiedAtMs <= 0 || verifiedAtMs > 8640000000000000)) {
      return null;
    }
    if (artifactRef != null && !mozeValidHandoffArtifactRef(artifactRef)) {
      return null;
    }
    final cleanTask = sourceTask == null ? null : _cleanOptionalLabel(sourceTask);
    if (sourceTask != null && cleanTask == null) return null;
    final cleanDevice =
        sourceDevice == null ? null : _cleanOptionalLabel(sourceDevice);
    if (sourceDevice != null && cleanDevice == null) return null;
    String? cleanSha;
    if (sha256 != null) {
      if (!_shaRe.hasMatch(sha256)) return null;
      cleanSha = sha256;
    }
    if (direction == MozeHandoffDirection.macToPhone && cleanSha == null) {
      return null;
    }
    final result = duplicate
        ? MozeHandoffResult.duplicate
        : recovered
            ? MozeHandoffResult.recovered
            : MozeHandoffResult.saved;
    final raw = <String, Object?>{
      'id': id,
      'dir': direction.wireName,
      'ws': workspace,
      'dev': deviceId,
      'label': mozeHandoffLabel(deviceLabel, deviceId),
      'at': atMs,
      'size': size,
      'from': requestedName,
      'saved': savedName,
      if (cleanSha != null) 'sha': cleanSha,
      if (transferId != null) 'tx': transferId,
      if (uploadId != null) 'up': uploadId,
      if (verifiedAtMs != null) 'vf': verifiedAtMs,
      if (artifactRef != null) 'ref': artifactRef,
      if (cleanTask != null) 'task': cleanTask,
      if (cleanDevice != null) 'sdev': cleanDevice,
      'result': result.wireName,
    };
    return MozeHandoffRecord.fromRecord(raw);
  }

  Future<MozeHandoffRecord?> _addRecord(
      MozeHandoffRecord record, String? pendingId) async {
    await ensureLoaded();
    _records[record.id] = record;
    if (pendingId != null) _pending.remove(pendingId);
    _prune();
    notifyListeners();
    await _persist();
    return record;
  }

  /// Records a phone -> Mac receipt returned by uploadDesktopFile. Returns null
  /// (and stores nothing) when any receipt field is invalid.
  Future<MozeHandoffRecord?> recordPhoneToMacReceipt({
    required String macId,
    String? macLabel,
    required String workspace,
    required String requestedName,
    required String? savedName,
    required int size,
    String? sha256,
    String? transferId,
    String? uploadId,
    int? verifiedAtMs,
    String? artifactRef,
    String? sourceTask,
    String? sourceDevice,
    String? pendingId,
    bool recovered = false,
    int? atMs,
  }) async {
    final record = _buildRecord(
      id: _newRecordId(),
      direction: MozeHandoffDirection.phoneToMac,
      workspace: workspace,
      deviceId: macId,
      deviceLabel: macLabel,
      requestedName: requestedName,
      savedName: savedName,
      size: size,
      sha256: sha256,
      duplicate: false,
      recovered: recovered,
      atMs: atMs ?? clock().millisecondsSinceEpoch,
      transferId: transferId,
      uploadId: uploadId,
      verifiedAtMs: verifiedAtMs,
      artifactRef: artifactRef,
      sourceTask: sourceTask,
      sourceDevice: sourceDevice,
    );
    if (record == null) return null;
    return _addRecord(record, pendingId);
  }

  /// Records a Mac -> phone receipt returned by receiveCompanionFile. The
  /// receiver digest is mandatory and a Mac upload id is never accepted here.
  Future<MozeHandoffRecord?> recordMacToPhoneReceipt({
    required String macId,
    String? macLabel,
    required String workspace,
    required String requestedName,
    required String? savedName,
    required int size,
    required String? sha256,
    bool duplicate = false,
    String? transferId,
    int? verifiedAtMs,
    String? artifactRef,
    String? sourceTask,
    String? sourceDevice,
    String? pendingId,
    bool recovered = false,
    int? atMs,
  }) async {
    final record = _buildRecord(
      id: _newRecordId(),
      direction: MozeHandoffDirection.macToPhone,
      workspace: workspace,
      deviceId: macId,
      deviceLabel: macLabel,
      requestedName: requestedName,
      savedName: savedName,
      size: size,
      sha256: sha256,
      duplicate: duplicate,
      recovered: recovered,
      atMs: atMs ?? clock().millisecondsSinceEpoch,
      transferId: transferId,
      uploadId: null,
      verifiedAtMs: verifiedAtMs,
      artifactRef: artifactRef,
      sourceTask: sourceTask,
      sourceDevice: sourceDevice,
    );
    if (record == null) return null;
    return _addRecord(record, pendingId);
  }

  /// Tracks or refreshes an in-progress/unconfirmed transfer before the native
  /// call starts. The original transfer id and creation time are preserved on
  /// retry so verification after a restart uses the same identifier.
  Future<MozePendingHandoff?> trackPending({
    required String id,
    required MozeHandoffDirection direction,
    required String workspace,
    required String deviceId,
    String? deviceLabel,
    required String requestedName,
    int? size,
    int? atMs,
  }) async {
    await ensureLoaded();
    final existing = _pending[id];
    final created = existing?.atMs ?? atMs ?? clock().millisecondsSinceEpoch;
    final raw = <String, Object?>{
      'id': id,
      'dir': direction.wireName,
      'ws': workspace,
      'dev': deviceId,
      'label': mozeHandoffLabel(deviceLabel, deviceId),
      'name': requestedName,
      if (size != null) 'size': size,
      'at': created,
      'state': MozePendingState.unconfirmed.wireName,
    };
    final pending = MozePendingHandoff.fromRecord(raw);
    if (pending == null) return null;
    if (existing != null &&
        (existing.direction != direction ||
            existing.deviceId != pending.deviceId ||
            existing.workspace != pending.workspace ||
            existing.requestedName != pending.requestedName)) {
      return null;
    }
    _pending[id] = pending;
    _prune();
    notifyListeners();
    await _persist();
    return pending;
  }

  Future<bool> markPendingNeedsReselect(String id) async {
    await ensureLoaded();
    final existing = _pending[id];
    if (existing == null) return false;
    if (existing.state != MozePendingState.needsReselect) {
      _pending[id] = existing.withState(MozePendingState.needsReselect);
      notifyListeners();
      await _persist();
    }
    return true;
  }

  Future<bool> removePending(String id) async {
    await ensureLoaded();
    if (_pending.remove(id) == null) return false;
    notifyListeners();
    await _persist();
    return true;
  }

  /// Converts a verified pending transfer into a saved record. Identity fields
  /// (name, size, digest) must match the pending entry and receipt rules.
  Future<MozeHandoffRecord?> confirmPending({
    required String pendingId,
    required String? savedName,
    required int size,
    String? sha256,
    String? uploadId,
    int? atMs,
  }) async {
    await ensureLoaded();
    final pending = _pending[pendingId];
    if (pending == null) return null;
    final now = atMs ?? clock().millisecondsSinceEpoch;
    final record = _buildRecord(
      id: _newRecordId(),
      direction: pending.direction,
      workspace: pending.workspace,
      deviceId: pending.deviceId,
      deviceLabel: pending.deviceLabel,
      requestedName: pending.requestedName,
      savedName: savedName,
      size: size,
      sha256: sha256,
      duplicate: false,
      recovered: true,
      atMs: now,
      expectedSize: pending.size,
      transferId: pending.id,
      uploadId: uploadId,
      verifiedAtMs: now,
    );
    if (record == null) return null;
    _pending.remove(pendingId);
    _records[record.id] = record;
    _prune();
    notifyListeners();
    await _persist();
    return record;
  }

  /// Removes one completed record from this phone. Never touches the file.
  Future<bool> clearRecord(String id) async {
    await ensureLoaded();
    if (_records.remove(id) == null) return false;
    notifyListeners();
    await _persist();
    return true;
  }

  /// Removes completed records for a device (optionally within one workspace).
  /// Pending/in-progress transfers are handled separately and stay untouched.
  Future<int> clearForDevice(String deviceId, {String? workspace}) async {
    await ensureLoaded();
    final drop = _records.values
        .where((record) =>
            record.deviceId == deviceId &&
            (workspace == null || record.workspace == workspace))
        .map((record) => record.id)
        .toList();
    if (drop.isEmpty) return 0;
    for (final id in drop) {
      _records.remove(id);
    }
    notifyListeners();
    await _persist();
    return drop.length;
  }

  /// Removes all completed records. Pending/in-progress transfers stay.
  Future<int> clearAll() async {
    await ensureLoaded();
    final count = _records.length;
    if (count == 0) return 0;
    _records.clear();
    notifyListeners();
    await _persist();
    return count;
  }

  /// Records that the owning device re-verified the saved file identity.
  Future<MozeHandoffRecord?> markRecordVerified(String id) async {
    await ensureLoaded();
    final existing = _records[id];
    if (existing == null) return null;
    final now = clock().millisecondsSinceEpoch;
    final raw = Map<String, Object?>.from(existing.toRecord())..['vf'] = now;
    final parsed = MozeHandoffRecord.fromRecord(raw);
    if (parsed == null) return null;
    _records[id] = parsed;
    notifyListeners();
    await _persist();
    return parsed;
  }

  /// Associates a saved transfer record with a task artifact only when the
  /// caller has a stable artifact reference. A file name is never used here.
  Future<MozeHandoffRecord?> linkRecordArtifact(
    String id, {
    required String artifactRef,
    String? sourceTask,
    String? sourceDevice,
  }) async {
    await ensureLoaded();
    final existing = _records[id];
    if (existing == null) return null;
    if (!mozeValidHandoffArtifactRef(artifactRef)) return null;
    final raw = Map<String, Object?>.from(existing.toRecord())
      ..['ref'] = artifactRef;
    if (sourceTask != null) raw['task'] = sourceTask;
    if (sourceDevice != null) raw['sdev'] = sourceDevice;
    final parsed = MozeHandoffRecord.fromRecord(raw);
    if (parsed == null) return null;
    _records[id] = parsed;
    notifyListeners();
    await _persist();
    return parsed;
  }

  /// Records with an exact stable artifact reference, newest first.
  List<MozeHandoffRecord> recordsForArtifact(String artifactRef) {
    if (!mozeValidHandoffArtifactRef(artifactRef)) return const [];
    final rows = _records.values
        .where((record) => record.artifactRef == artifactRef)
        .toList()
      ..sort((a, b) {
        final byTime = b.atMs.compareTo(a.atMs);
        return byTime != 0 ? byTime : b.id.compareTo(a.id);
      });
    return List.unmodifiable(rows);
  }

  /// Newest saved record in [workspace] that still has enough identity or
  /// digest evidence to verify. Pending transfers are not part of this entry;
  /// they stay in the existing history/pending list. Clearing a record removes
  /// it here synchronously because this reads the same ledger.
  MozeHandoffRecord? latestForWorkspace(String workspace, {DateTime? now}) {
    if (!mozeValidHandoffScope(workspace)) return null;
    final at = (now ?? clock()).millisecondsSinceEpoch;
    for (final record in records) {
      if (record.workspace != workspace) continue;
      if (at - record.atMs > mozeHandoffMaxAge.inMilliseconds) continue;
      if (!record.hasVerificationIdentity &&
          record.sha256 == null &&
          record.direction != MozeHandoffDirection.macToPhone) {
        continue;
      }
      return record;
    }
    return null;
  }

  /// Other saved records in the same workspace/device with the same visible
  /// saved name but different size or content digest. A matching name is never
  /// treated as proof that the bytes are the same.
  List<MozeHandoffRecord> sameNamePeers(MozeHandoffRecord record) {
    final out = _records.values.where((other) {
      if (other.id == record.id) return false;
      if (other.workspace != record.workspace ||
          other.deviceId != record.deviceId ||
          other.savedName != record.savedName) {
        return false;
      }
      if (other.size != record.size) return true;
      if (other.sha256 != null && record.sha256 != null) {
        return other.sha256 != record.sha256;
      }
      return other.transferId != record.transferId &&
          (other.sha256 == null) != (record.sha256 == null);
    }).toList()
      ..sort((a, b) => b.atMs.compareTo(a.atMs));
    return List.unmodifiable(out);
  }

  /// True when at least one same-name peer has known different content.
  bool hasDifferentContentPeer(MozeHandoffRecord record) =>
      sameNamePeers(record).any((other) =>
          other.size != record.size ||
          (other.sha256 != null &&
              record.sha256 != null &&
              other.sha256 != record.sha256));

  /// Same-name records whose content cannot be proved equal or different.
  bool hasUnverifiedPeers(MozeHandoffRecord record) =>
      sameNamePeers(record).any((other) =>
          other.size == record.size &&
          (other.sha256 == null || record.sha256 == null));
}

// ---------------------------------------------------------------------------
// Item 29: verify an interrupted transfer by its original id, then resume.
// ---------------------------------------------------------------------------

class MozeHandoffResumeCapabilities {
  const MozeHandoffResumeCapabilities({
    this.verifyById = true,
    this.segmentedResume = false,
  });

  /// Host can query saved state using the original transfer id.
  final bool verifyById;

  /// Protocol supports verifying already-transferred chunks and continuing.
  /// The current upload protocol does not, so the UI must say "Re-upload".
  final bool segmentedResume;
}

enum MozeVerifyStatus {
  found,
  notFound,
  needsReselect,
  unsupported,
  offline,
  unpaired,
  revoked,
  failed,
  processing,
  unableToVerify,
  mismatch,
  workspaceChanged,
}

class MozeVerifyOutcome {
  const MozeVerifyOutcome(this.status,
      {this.savedName, this.size, this.sha256, this.uploadId});
  final MozeVerifyStatus status;
  final String? savedName;
  final int? size;
  final String? sha256;

  /// Actual Mac upload id returned with a verified receipt. Only phone -> Mac
  /// verification can carry one.
  final String? uploadId;
}

abstract class MozeHandoffResumeGateway {
  MozeHandoffResumeCapabilities capabilitiesFor(MozeHandoffDirection direction);
  Future<MozeVerifyOutcome> verify(MozePendingHandoff pending);
}

/// Default gateway: queries the host by the original local transfer id and
/// degrades honestly to "unsupported" when the host has no such method.
class MozeChannelHandoffResumeGateway implements MozeHandoffResumeGateway {
  const MozeChannelHandoffResumeGateway({
    this.capabilities = const MozeHandoffResumeCapabilities(),
  });

  final MozeHandoffResumeCapabilities capabilities;

  @override
  MozeHandoffResumeCapabilities capabilitiesFor(MozeHandoffDirection direction) =>
      capabilities;

  @override
  Future<MozeVerifyOutcome> verify(MozePendingHandoff pending) async {
    try {
      final raw = await mozeFrontendChannel.invokeMapMethod<String, Object?>(
        'verifyHandoffTransfer',
        {
          'transferId': pending.id,
          'direction': pending.direction.wireName,
          'deviceId': pending.deviceId,
          'workspace': pending.workspace,
          'name': pending.requestedName,
          if (pending.size != null) 'size': pending.size,
        },
      ).timeout(const Duration(seconds: 12));
      if (raw == null) return const MozeVerifyOutcome(MozeVerifyStatus.failed);
      final status = switch (raw['status']) {
        'found' => MozeVerifyStatus.found,
        'not_found' || 'missing' => MozeVerifyStatus.notFound,
        'needs_reselect' || 'expired' || 'permission' =>
          MozeVerifyStatus.needsReselect,
        'unsupported' => MozeVerifyStatus.unsupported,
        'offline' => MozeVerifyStatus.offline,
        'unpaired' => MozeVerifyStatus.unpaired,
        'revoked' => MozeVerifyStatus.revoked,
        'processing' => MozeVerifyStatus.processing,
        'unable_to_verify' => MozeVerifyStatus.unableToVerify,
        'mismatch' || 'identity_mismatch' => MozeVerifyStatus.mismatch,
        'workspace_changed' => MozeVerifyStatus.workspaceChanged,
        _ => MozeVerifyStatus.failed,
      };
      final name = raw['name'];
      final size = raw['size'];
      final sha = raw['sha256'];
      final uploadId = raw['uploadId'];
      return MozeVerifyOutcome(
        status,
        savedName: name is String ? name : null,
        size: size is int ? size : null,
        sha256: sha is String ? sha : null,
        uploadId: uploadId is String && mozeValidHandoffUploadId(uploadId)
            ? uploadId
            : null,
      );
    } on MissingPluginException {
      return const MozeVerifyOutcome(MozeVerifyStatus.unsupported);
    } on TimeoutException {
      return const MozeVerifyOutcome(MozeVerifyStatus.offline);
    } on PlatformException catch (error) {
      final code = error.code.toLowerCase();
      final status = (code.contains('expire') || code.contains('permission') || code.contains('needs_reselect'))
          ? MozeVerifyStatus.needsReselect
          : code.contains('offline')
              ? MozeVerifyStatus.offline
              : code.contains('unpaired')
                  ? MozeVerifyStatus.unpaired
                  : code.contains('revoked')
                      ? MozeVerifyStatus.revoked
                      : code.contains('unsupported')
                          ? MozeVerifyStatus.unsupported
                          : code.contains('unable_to_verify')
                              ? MozeVerifyStatus.unableToVerify
                              : code.contains('workspace_changed')
                                  ? MozeVerifyStatus.workspaceChanged
                                  : code.contains('mismatch')
                                      ? MozeVerifyStatus.mismatch
                                      : code.contains('processing')
                                          ? MozeVerifyStatus.processing
                                          : MozeVerifyStatus.failed;
      return MozeVerifyOutcome(status);
    } catch (_) {
      return const MozeVerifyOutcome(MozeVerifyStatus.failed);
    }
  }
}

enum MozeResumeOutcomeStatus {
  confirmed,
  notFound,
  needsReselect,
  identityMismatch,
  unsupported,
  offline,
  unpaired,
  revoked,
  failed,
  missingRecord,
  busy,
  processing,
  unableToVerify,
  workspaceChanged,
}

class MozeResumeOutcome {
  const MozeResumeOutcome(this.status, {this.record});
  final MozeResumeOutcomeStatus status;
  final MozeHandoffRecord? record;
  bool get confirmed => status == MozeResumeOutcomeStatus.confirmed;

  String message(bool zh) => switch (status) {
        MozeResumeOutcomeStatus.confirmed => zh
            ? '已确认保存，记录已更新。'
            : 'Saved state confirmed. The record was updated.',
        MozeResumeOutcomeStatus.notFound => zh
            ? '目标设备尚未保存此文件，请重新选择文件再上传。'
            : 'The target has not saved this file yet. Choose the file again to upload it.',
        MozeResumeOutcomeStatus.needsReselect => zh
            ? '原文件访问权限已失效，请重新选择文件。'
            : 'File access expired. Choose the file again.',
        MozeResumeOutcomeStatus.identityMismatch => zh
            ? '已保存的文件与本次传输不一致，请重新选择文件。'
            : 'The saved file does not match this transfer. Choose the file again.',
        MozeResumeOutcomeStatus.unsupported => zh
            ? '当前版本无法核对上次的传输结果，请重新选择文件并重新上传（不支持断点续传）。'
            : 'This version cannot check the previous result. Choose the file again; it is uploaded again, not resumed.',
        MozeResumeOutcomeStatus.unableToVerify => zh
            ? '这条旧记录缺少传输编号关联，无法自动核对；请重新选择文件。'
            : 'This older record has no linked transfer identity, so it cannot be verified automatically. Choose the file again.',
        MozeResumeOutcomeStatus.offline => zh
            ? '设备离线，连接后再核实。'
            : 'The device is offline. Check again when it is connected.',
        MozeResumeOutcomeStatus.unpaired => zh
            ? '此设备已解除配对，无法核对此传输。'
            : 'This device is no longer paired. The transfer cannot be verified.',
        MozeResumeOutcomeStatus.revoked => zh
            ? '授权已撤销或过期，无法核对此传输。'
            : 'Access was revoked or expired. The transfer cannot be verified.',
        MozeResumeOutcomeStatus.processing => zh
            ? '目标设备仍在处理这次传输，请稍后再核实。'
            : 'The target is still processing this transfer. Check again shortly.',
        MozeResumeOutcomeStatus.workspaceChanged => zh
            ? '请切换到保存此文件时的工作区。'
            : 'Switch to the workspace where this file was saved.',
        MozeResumeOutcomeStatus.failed => zh
            ? '无法核对保存状态，请重试。'
            : 'Could not check the saved state. Try again.',
        MozeResumeOutcomeStatus.missingRecord => zh
            ? '此传输记录已不存在。'
            : 'This transfer record is no longer available.',
        MozeResumeOutcomeStatus.busy => zh ? '正在核实中。' : 'A check is already running.',
      };
}

class MozeHandoffResumer {
  MozeHandoffResumer({
    MozeHandoffLedger? ledger,
    MozeHandoffResumeGateway? gateway,
  })  : ledger = ledger ?? MozeHandoffLedger.instance,
        gateway = gateway ?? const MozeChannelHandoffResumeGateway();

  final MozeHandoffLedger ledger;
  final MozeHandoffResumeGateway gateway;
  final Set<String> _inFlight = <String>{};

  MozeHandoffResumeCapabilities capabilitiesFor(MozeHandoffDirection direction) =>
      gateway.capabilitiesFor(direction);

  /// "Re-upload" unless the protocol actually supports segmented verification.
  String reuploadLabel(MozeHandoffDirection direction, bool zh) =>
      capabilitiesFor(direction).segmentedResume
          ? (zh ? '断点续传' : 'Resume from last chunk')
          : (zh ? '重新上传' : 'Re-upload');

  String reuploadHint(MozeHandoffDirection direction, bool zh) =>
      capabilitiesFor(direction).segmentedResume
          ? (zh
              ? '目标设备会先核对已保存的分段，再继续传输。'
              : 'The target verifies saved chunks before continuing.')
          : (zh
              ? '当前协议不支持分段验证，会从头重新上传。'
              : 'This version cannot verify saved chunks; the file is uploaded again from the start.');

  /// Verifies a pending transfer by its original id. [attempts] allows a few
  /// bounded rechecks for a transiently unreachable target; it never causes an
  /// upload by itself.
  Future<MozeResumeOutcome> verifyPending(
    String id, {
    int attempts = 1,
    Duration retryDelay = const Duration(milliseconds: 120),
  }) async {
    final pending = ledger.pendingFor(id);
    if (pending == null) {
      return const MozeResumeOutcome(MozeResumeOutcomeStatus.missingRecord);
    }
    if (!_inFlight.add(id)) {
      return const MozeResumeOutcome(MozeResumeOutcomeStatus.busy);
    }
    try {
      final capabilities = capabilitiesFor(pending.direction);
      MozeVerifyOutcome outcome = const MozeVerifyOutcome(MozeVerifyStatus.unsupported);
      if (capabilities.verifyById) {
        final bounded = attempts.clamp(1, 4);
        for (var attempt = 0; attempt < bounded; attempt++) {
          if (attempt > 0) await Future<void>.delayed(retryDelay);
          outcome = await gateway.verify(pending);
          if (outcome.status != MozeVerifyStatus.offline &&
              outcome.status != MozeVerifyStatus.failed) {
            break;
          }
        }
      }
      switch (outcome.status) {
        case MozeVerifyStatus.found:
          final record = await ledger.confirmPending(
            pendingId: id,
            savedName: outcome.savedName,
            size: outcome.size ?? -1,
            sha256: outcome.sha256,
            uploadId: outcome.uploadId,
          );
          if (record != null) {
            return MozeResumeOutcome(MozeResumeOutcomeStatus.confirmed,
                record: record);
          }
          return const MozeResumeOutcome(MozeResumeOutcomeStatus.identityMismatch);
        case MozeVerifyStatus.notFound:
          return const MozeResumeOutcome(MozeResumeOutcomeStatus.notFound);
        case MozeVerifyStatus.needsReselect:
          await ledger.markPendingNeedsReselect(id);
          return const MozeResumeOutcome(MozeResumeOutcomeStatus.needsReselect);
        case MozeVerifyStatus.unsupported:
          return const MozeResumeOutcome(MozeResumeOutcomeStatus.unsupported);
        case MozeVerifyStatus.unableToVerify:
          return const MozeResumeOutcome(MozeResumeOutcomeStatus.unableToVerify);
        case MozeVerifyStatus.mismatch:
          return const MozeResumeOutcome(MozeResumeOutcomeStatus.identityMismatch);
        case MozeVerifyStatus.workspaceChanged:
          return const MozeResumeOutcome(MozeResumeOutcomeStatus.workspaceChanged);
        case MozeVerifyStatus.processing:
          return const MozeResumeOutcome(MozeResumeOutcomeStatus.processing);
        case MozeVerifyStatus.offline:
          return const MozeResumeOutcome(MozeResumeOutcomeStatus.offline);
        case MozeVerifyStatus.unpaired:
          return const MozeResumeOutcome(MozeResumeOutcomeStatus.unpaired);
        case MozeVerifyStatus.revoked:
          return const MozeResumeOutcome(MozeResumeOutcomeStatus.revoked);
        case MozeVerifyStatus.failed:
          return const MozeResumeOutcome(MozeResumeOutcomeStatus.failed);
      }
    } finally {
      _inFlight.remove(id);
    }
  }
}

// ---------------------------------------------------------------------------
// Item 28: open or locate the saved file through the target device.
// The record only carries identifiers; the target re-verifies permission and
// file identity (name, size, digest). No peer path is ever treated as local.
// ---------------------------------------------------------------------------

enum MozeHandoffFileAction { open, locate }

enum MozeHandoffFileStatus {
  opened,
  located,
  locatedParent,
  moved,
  replaced,
  missing,
  unpaired,
  revoked,
  offline,
  workspaceChanged,
  unsupported,
  unableToVerify,
  noApp,
  ambiguous,
  otherDevice,
  failed,
}

class MozeHandoffFileResult {
  const MozeHandoffFileResult(this.status, {required this.direction});
  final MozeHandoffFileStatus status;
  final MozeHandoffDirection direction;
  bool get success =>
      status == MozeHandoffFileStatus.opened ||
      status == MozeHandoffFileStatus.located ||
      status == MozeHandoffFileStatus.locatedParent;

  String message(bool zh) {
    final onMac = direction == MozeHandoffDirection.phoneToMac;
    return switch (status) {
      MozeHandoffFileStatus.opened => onMac
          ? (zh ? '已在 Mac 上打开。' : 'Opened on the Mac.')
          : (zh ? '已在手机上打开。' : 'Opened on this phone.'),
      MozeHandoffFileStatus.located => onMac
          ? (zh ? '已在 Mac 上定位保存的文件。' : 'Showed the saved file on the Mac.')
          : (zh ? '已在手机上定位保存的文件。' : 'Showed the saved file on this phone.'),
      MozeHandoffFileStatus.locatedParent => zh
          ? '系统文件管理器只能显示上级目录；文件位于 Moze 的「文件 › imports」。'
          : 'The system file manager can only show its own folders; the file is in Moze › Files › imports.',
      MozeHandoffFileStatus.moved => onMac
          ? (zh
              ? '文件已不在 Mac 的原保存位置，未打开；请在 Mac 上重新定位或核对。'
              : 'The file moved from where it was saved on the Mac. Nothing was opened; check on the Mac.')
          : (zh
              ? '文件已不在原保存位置，未打开；请重新选择或核对。'
              : 'The file moved from where it was saved. Nothing was opened; check or choose it again.'),
      MozeHandoffFileStatus.replaced => zh
          ? '该位置的文件已变化，未打开，也没有当作原文件。'
          : 'The file at that location changed. It was not opened and not treated as the original.',
      MozeHandoffFileStatus.missing => onMac
          ? (zh ? '保存的文件已不在 Mac 上。' : 'The saved file is no longer on the Mac.')
          : (zh ? '已保存的文件不在了。' : 'The saved file is no longer there.'),
      MozeHandoffFileStatus.unpaired => zh
          ? '此设备已解除配对，记录无法打开对端内容。'
          : 'This device is no longer paired. The record cannot open anything on it.',
      MozeHandoffFileStatus.revoked => zh
          ? '授权已撤销或过期，记录无法打开文件。'
          : 'Access was revoked or expired. The record cannot open the file.',
      MozeHandoffFileStatus.offline => zh
          ? '设备离线，连接后再试。'
          : 'The device is offline. Try again when it is connected.',
      MozeHandoffFileStatus.workspaceChanged => zh
          ? '请切换到保存此文件时的工作区。'
          : 'Switch to the workspace where this file was saved.',
      MozeHandoffFileStatus.unsupported => direction == MozeHandoffDirection.macToPhone
          ? (zh
              ? '当前版本还不能从记录直接打开本机文件。文件仍在「文件 › imports」中。'
              : 'This build cannot open saved files from history yet. The file stays in Files › imports on this phone.')
          : (zh
              ? '当前版本还不能从记录直接打开 Mac 上的文件。文件仍在 Mac 的「下载/Moze」中。'
              : 'This build cannot open files on the Mac from history yet. The file stays in Downloads/Moze on the Mac.'),
      MozeHandoffFileStatus.unableToVerify => zh
          ? '这条记录没有可核实的文件身份，无法自动打开；请重新选择文件或核对后再试。'
          : 'This record has no verifiable file identity, so it cannot be opened automatically. Check again or choose the file again.',
      MozeHandoffFileStatus.noApp => zh
          ? '没有应用能打开这种文件。可改用「定位」查看文件。'
          : 'No app can open this file type. Use Locate to show the file instead.',
      MozeHandoffFileStatus.ambiguous => zh
          ? '找到多个可能的文件，无法确认原文件，未打开。'
          : 'Several files could match this transfer, so nothing was opened.',
      MozeHandoffFileStatus.otherDevice => zh
          ? '文件保存在另一台设备上，请在对应设备上查看。'
          : 'This file is saved on the other device. View it there.',
      MozeHandoffFileStatus.failed => zh
          ? '无法打开文件，请重试。'
          : 'Could not open the file. Try again.',
    };
  }
}

class MozeHandoffFileService {
  MozeHandoffFileService({Future<Object?> Function(MethodCall call)? invoke})
      : _invoke = invoke ?? _defaultInvoke;

  final Future<Object?> Function(MethodCall call) _invoke;

  static Future<Object?> _defaultInvoke(MethodCall call) =>
      mozeFrontendChannel
          .invokeMethod<Object?>(call.method, call.arguments)
          .timeout(const Duration(seconds: 12));

  Future<MozeHandoffFileResult> openOrLocate(
    MozeHandoffRecord record, {
    required MozeHandoffFileAction action,
  }) async {
    final direction = record.direction;
    // Defense in depth: reject any record that is not in the strict receipt
    // shape before it can reach a native or peer file operation.
    if (!mozeValidHandoffName(record.requestedName) ||
        !mozeValidHandoffName(record.savedName) ||
        !mozeSavedNameMatches(record.requestedName, record.savedName) ||
        !mozeValidHandoffScope(record.workspace) ||
        !mozeValidHandoffDeviceId(record.deviceId) ||
        record.size < 0 ||
        record.size > direction.maxBytes ||
        (record.transferId != null &&
            !mozeValidHandoffTransferId(record.transferId)) ||
        (record.uploadId != null &&
            (direction != MozeHandoffDirection.phoneToMac ||
                !mozeValidHandoffUploadId(record.uploadId))) ||
        (record.sha256 != null && !_shaRe.hasMatch(record.sha256!)) ||
        (direction == MozeHandoffDirection.macToPhone &&
            record.sha256 == null)) {
      return MozeHandoffFileResult(MozeHandoffFileStatus.failed,
          direction: direction);
    }
    if (direction == MozeHandoffDirection.macToPhone) {
      // Target is this phone: re-check the active workspace permission first.
      final ticket = await WorkspaceScope.capture();
      if (ticket == null) {
        return MozeHandoffFileResult(MozeHandoffFileStatus.workspaceChanged,
            direction: direction);
      }
      if (ticket.scope != record.workspace) {
        return MozeHandoffFileResult(MozeHandoffFileStatus.workspaceChanged,
            direction: direction);
      }
    } else {
      // Target is the Mac: re-check pairing, revocation and online state when
      // the host exposes a paired-device list. A host that owns the saved file
      // locally (the macOS app) has no such list; its native open/locate still
      // re-verifies the persisted receipt and file identity before acting.
      Object? raw;
      var pairingListed = true;
      try {
        raw = await _invoke(const MethodCall('getComputerConnections'));
      } on MissingPluginException {
        pairingListed = false;
      } catch (_) {
        return MozeHandoffFileResult(MozeHandoffFileStatus.failed,
            direction: direction);
      }
      if (pairingListed && raw is! List) {
        return MozeHandoffFileResult(MozeHandoffFileStatus.failed,
            direction: direction);
      }
      if (pairingListed) {
        Map? match;
        for (final row in raw as List) {
          if (row is Map && row['id'] == record.deviceId) {
            if (match != null) {
              // Duplicate identities are never trusted.
              return MozeHandoffFileResult(MozeHandoffFileStatus.unpaired,
                  direction: direction);
            }
            match = row;
          }
        }
        if (match == null || match['paired'] == false) {
          return MozeHandoffFileResult(MozeHandoffFileStatus.unpaired,
              direction: direction);
        }
        final state = match['state'];
        if (match['revoked'] == true || state == 'revoked' || state == 'expired') {
          return MozeHandoffFileResult(MozeHandoffFileStatus.revoked,
              direction: direction);
        }
        if (state == 'unpaired' || state == 'disconnected') {
          return MozeHandoffFileResult(MozeHandoffFileStatus.unpaired,
              direction: direction);
        }
        if (state != 'connected' || match['online'] != true) {
          return MozeHandoffFileResult(MozeHandoffFileStatus.offline,
              direction: direction);
        }
      }
    }
    final method = action == MozeHandoffFileAction.open
        ? 'openHandoffFile'
        : 'locateHandoffFile';
    Object? reply;
    try {
      reply = await _invoke(MethodCall(method, {
        'recordId': record.id,
        'direction': direction.wireName,
        'deviceId': record.deviceId,
        'workspace': record.workspace,
        'folder': direction.folder,
        'name': record.savedName,
        'size': record.size,
        if (record.sha256 != null) 'sha256': record.sha256,
        if (record.transferId != null) 'transferId': record.transferId,
        if (record.uploadId != null) 'uploadId': record.uploadId,
      }));
    } on MissingPluginException {
      return MozeHandoffFileResult(MozeHandoffFileStatus.unsupported,
          direction: direction);
    } on PlatformException catch (error) {
      return _fromCode(error.code, direction);
    } catch (_) {
      return MozeHandoffFileResult(MozeHandoffFileStatus.failed,
          direction: direction);
    }
    return _parseReply(reply, record, action);
  }

  MozeHandoffFileResult _fromCode(String rawCode, MozeHandoffDirection d) {
    final code = rawCode.toLowerCase();
    final status = switch (code) {
      'moved' => MozeHandoffFileStatus.moved,
      'replaced' || 'file_changed' || 'file_invalid' =>
        MozeHandoffFileStatus.replaced,
      'missing' || 'not_found' || 'file_unavailable' =>
        MozeHandoffFileStatus.missing,
      'unpaired' => MozeHandoffFileStatus.unpaired,
      'revoked' ||
      'permission' ||
      'expired' ||
      'computer_revoked' ||
      'computer_expired' ||
      'computer_permission' =>
        MozeHandoffFileStatus.revoked,
      'offline' || 'computer_offline' => MozeHandoffFileStatus.offline,
      'workspace_changed' || 'file_workspace' =>
        MozeHandoffFileStatus.workspaceChanged,
      'unsupported' => MozeHandoffFileStatus.unsupported,
      'unable_to_verify' => MozeHandoffFileStatus.unableToVerify,
      'no_app' => MozeHandoffFileStatus.noApp,
      'ambiguous' => MozeHandoffFileStatus.ambiguous,
      'other_device' => MozeHandoffFileStatus.otherDevice,
      'located_parent' || 'parent' => MozeHandoffFileStatus.locatedParent,
      _ => MozeHandoffFileStatus.failed,
    };
    return MozeHandoffFileResult(status, direction: d);
  }

  MozeHandoffFileResult _parseReply(
      Object? reply, MozeHandoffRecord record, MozeHandoffFileAction action) {
    final direction = record.direction;
    if (reply is! Map) {
      return MozeHandoffFileResult(MozeHandoffFileStatus.failed,
          direction: direction);
    }
    final rawStatus = reply['status'];
    bool identityMatches() =>
        reply['name'] == record.savedName &&
        reply['size'] == record.size &&
        (record.sha256 == null || reply['sha256'] == record.sha256) &&
        (!reply.containsKey('folder') || reply['folder'] == direction.folder) &&
        (direction != MozeHandoffDirection.macToPhone ||
            (reply['workspace'] == record.workspace &&
                reply['folder'] == 'imports'));
    if (rawStatus == 'located_parent' || rawStatus == 'parent') {
      // A parent-folder-only result never opens the file; if identity is
      // present it must still agree with the record.
      final hasIdentity = reply.containsKey('name') ||
          reply.containsKey('size') ||
          reply.containsKey('sha256');
      if (hasIdentity && !identityMatches()) {
        return MozeHandoffFileResult(MozeHandoffFileStatus.replaced,
            direction: direction);
      }
      return MozeHandoffFileResult(MozeHandoffFileStatus.locatedParent,
          direction: direction);
    }
    const verifiedStatuses = {'verified', 'ok', 'opened', 'located'};
    if (verifiedStatuses.contains(rawStatus)) {
      // Target device re-verifies file identity; the reply must agree with the
      // record before anything counts as opened or located.
      if (!identityMatches()) {
        return MozeHandoffFileResult(MozeHandoffFileStatus.replaced,
            direction: direction);
      }
      final status = switch (rawStatus) {
        'opened' => MozeHandoffFileStatus.opened,
        'located' => MozeHandoffFileStatus.located,
        _ => action == MozeHandoffFileAction.open
            ? MozeHandoffFileStatus.opened
            : MozeHandoffFileStatus.located,
      };
      return MozeHandoffFileResult(status, direction: direction);
    }
    final status = switch (rawStatus) {
      'moved' => MozeHandoffFileStatus.moved,
      'replaced' => MozeHandoffFileStatus.replaced,
      'missing' || 'not_found' => MozeHandoffFileStatus.missing,
      'unpaired' => MozeHandoffFileStatus.unpaired,
      'revoked' || 'permission' || 'expired' => MozeHandoffFileStatus.revoked,
      'offline' => MozeHandoffFileStatus.offline,
      'workspace_changed' => MozeHandoffFileStatus.workspaceChanged,
      'unsupported' => MozeHandoffFileStatus.unsupported,
      'unable_to_verify' || 'mapping' => MozeHandoffFileStatus.unableToVerify,
      'no_app' => MozeHandoffFileStatus.noApp,
      'ambiguous' => MozeHandoffFileStatus.ambiguous,
      'other_device' => MozeHandoffFileStatus.otherDevice,
      'located_parent' || 'parent' => MozeHandoffFileStatus.locatedParent,
      _ => MozeHandoffFileStatus.failed,
    };
    return MozeHandoffFileResult(status, direction: direction);
  }
}

/// Kept for callers that want a typed target without depending on switch UI.
MozeSwitchTarget mozeHandoffTargetFor(
    MozeHandoffRecord record, String? label) {
  final macId = record.workspace.startsWith('mac:')
      ? record.workspace.substring(4)
      : record.deviceId;
  return MozeSwitchTarget(
    computerId: macId,
    label: label ?? record.deviceLabel,
    state: MozeSwitchTargetState.ready,
  );
}
