import 'dart:async';

import 'package:flutter/services.dart';

import 'core/moze_bridge.dart' show mozeFrontendChannel;

enum PrimaryMode { phoneFirst, computerFirst }

enum PrimaryHealth { unpaired, offline, reconnecting, incompatible, connected }

/// Where the shell can *request* an existing workspace. This is neither an
/// authorization grant nor an instruction to move, merge or copy user data.
/// Each real operation still passes the native credential and workspace fences.
final class PrimaryRoute {
  const PrimaryRoute._(this.isRemote, this.peerId, this.health);

  final bool isRemote;
  final String? peerId;
  final PrimaryHealth health;

  bool get canOpen => health == PrimaryHealth.connected;
  bool get requiresProbe =>
      isRemote && peerId != null && health == PrimaryHealth.offline;
}

/// Local preference, independent of the current WorkspaceScope and pairing store.
/// A 409 upgrade with no record has the phone-first default but must not switch
/// an existing session. Never infer a target from discovery order or labels.
final class PrimaryCore {
  const PrimaryCore({this.mode = PrimaryMode.phoneFirst, this.peerId})
      : _stored = true,
        _failure = null;

  const PrimaryCore._unconfigured([this._failure])
      : mode = PrimaryMode.phoneFirst,
        peerId = null,
        _stored = false;

  final PrimaryMode mode;
  final String? peerId;
  final bool _stored;
  final PrimaryHealth? _failure;

  bool get hasPreference => _stored && valid;
  bool get valid =>
      _failure == null && (peerId == null || validPeerId(peerId!));

  static final _peerId = RegExp(r'^[A-Za-z0-9_-]{1,80}$');
  static bool validPeerId(String peerId) =>
      peerId.isNotEmpty && peerId.length <= 80 && _peerId.hasMatch(peerId);

  bool isRemote({required bool isMac}) => isMac
      ? mode == PrimaryMode.phoneFirst
      : mode == PrimaryMode.computerFirst;

  factory PrimaryCore.fromMap(Object? record) {
    if (record == null) return const PrimaryCore._unconfigured();
    const invalid = PrimaryCore._unconfigured(PrimaryHealth.incompatible);
    if (record is! Map ||
        record['version'] is! int ||
        record['version'] != 1 ||
        record.keys.any(
            (key) => key != 'version' && key != 'mode' && key != 'peerId')) {
      return invalid;
    }
    final mode = switch (record['mode']) {
      'phoneFirst' => PrimaryMode.phoneFirst,
      'computerFirst' => PrimaryMode.computerFirst,
      _ => null,
    };
    final id = record['peerId'];
    if (mode == null || (id != null && (id is! String || !validPeerId(id)))) {
      return invalid;
    }
    return PrimaryCore(mode: mode, peerId: id as String?);
  }

  Map<String, Object> toMap() {
    if (!valid) throw StateError('Invalid primary core preference');
    return {
      'version': 1,
      'mode': mode.name,
      if (peerId != null) 'peerId': peerId!,
    };
  }

  static Future<PrimaryCore> load() async {
    try {
      final record = await mozeFrontendChannel
          .invokeMethod<Object?>('getPrimaryCore')
          .timeout(const Duration(seconds: 5));
      return PrimaryCore.fromMap(record);
    } on MissingPluginException {
      return const PrimaryCore._unconfigured(PrimaryHealth.incompatible);
    } on PlatformException {
      return const PrimaryCore._unconfigured(PrimaryHealth.offline);
    } on TimeoutException {
      return const PrimaryCore._unconfigured(PrimaryHealth.offline);
    }
  }

  Future<bool> save() async {
    if (!valid) return false;
    try {
      final saved = await mozeFrontendChannel
          .invokeMethod<Object?>('setPrimaryCore', toMap())
          .timeout(const Duration(seconds: 5));
      return saved == true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    } on TimeoutException {
      // A late write may have committed. Never retry or switch on its behalf.
      return false;
    }
  }

  /// Resolve against the latest native paired-device list only, never a
  /// discovery list or a cache. Pass reconnecting during a live refresh.
  /// Local connected means the local workspace, not a paired connection.
  PrimaryRoute resolve({
    required bool isMac,
    required Iterable<Map> peers,
    bool reconnecting = false,
  }) {
    final remote = isRemote(isMac: isMac);
    if (!valid) {
      return PrimaryRoute._(
          remote, null, _failure ?? PrimaryHealth.incompatible);
    }
    if (!remote) {
      return const PrimaryRoute._(false, null, PrimaryHealth.connected);
    }
    final id = peerId;
    PrimaryRoute result(PrimaryHealth health) =>
        PrimaryRoute._(true, id, health);
    if (id == null) return result(PrimaryHealth.unpaired);
    Map? peer;
    for (final row in peers) {
      if (row['id'] != id) continue;
      if (peer != null) return result(PrimaryHealth.unpaired);
      peer = row;
    }
    if (peer == null || peer['paired'] == false || peer['revoked'] == true) {
      return result(PrimaryHealth.unpaired);
    }
    final state = peer['state'];
    switch (state) {
      case 'unpaired':
      case 'revoked':
      case 'expired':
      case 'disconnected':
        return result(PrimaryHealth.unpaired);
      case 'incompatible':
      case 'unsupported':
      case 'versionMismatch':
        return result(PrimaryHealth.incompatible);
    }
    if (isMac &&
        peer.containsKey('protocol') &&
        (peer['protocol'] is! int || peer['protocol'] != 1)) {
      return result(PrimaryHealth.incompatible);
    }
    if (reconnecting || state == 'reconnecting') {
      return result(PrimaryHealth.reconnecting);
    }
    if (state != 'connected') return result(PrimaryHealth.offline);
    if (isMac) {
      // An incoming phone stream and a previously shared snapshot cannot
      // authorize a reverse mount. Require an explicit scoped live handshake.
      final scopes = peer['capabilities'];
      if (peer['reverseAuthorized'] != true ||
          peer['protocol'] != 1 ||
          scopes is! List ||
          !scopes.contains('workspace.read') ||
          peer['online'] == false ||
          peer['connected'] == false) {
        return result(PrimaryHealth.offline);
      }
    } else if (peer['online'] != true) {
      // RemoteComputerLink.list authenticates /api/companion/endpoints.
      // getActiveWorkspace.connected alone means a stored credential exists.
      return result(PrimaryHealth.offline);
    }
    return result(PrimaryHealth.connected);
  }
}

/// Network presence is derived only from an exact-peer authenticated relay
/// response. Pairing, snapshots and a last-seen timestamp are not freshness.
PrimaryHealth primaryPhoneRelayHealth(String peer, Object? state) {
  if (!PrimaryCore.validPeerId(peer) || state is! Map ||
      state['deviceId'] is! String || state['deviceId'] != peer) {
    return PrimaryHealth.offline;
  }
  final version = state['v'];
  if (version is! int || version < 1) return PrimaryHealth.offline;
  if (version != 1) return PrimaryHealth.incompatible;
  if (state['paired'] == false) return PrimaryHealth.unpaired;
  return state['connected'] == true
      ? PrimaryHealth.connected
      : PrimaryHealth.offline;
}
