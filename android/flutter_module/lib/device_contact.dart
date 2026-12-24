/// Per-device contact and capability facts.
///
/// The four capabilities are confirmed independently from real evidence:
/// live presence, a fresh workspace read, a verified file action, and a
/// confirmed desktop-control session. Missing or stale confirmations never
/// turn into a claim that another capability is ready.
library;

enum MozeDeviceFacet {
  online,
  workspaceReadable,
  fileAccessible,
  desktopControllable,
}

enum MozeFacetState { confirmed, unverified, notAllowed, failed }

class MozeFacetStatus {
  const MozeFacetStatus(this.state, {this.at, this.granted});

  final MozeFacetState state;
  final DateTime? at;

  /// Whether the device grant for this facet is known to be present.
  /// null means the grant itself has not been verified yet.
  final bool? granted;

  bool get isConfirmed => state == MozeFacetState.confirmed;
}

class _ContactMarks {
  DateTime? contact;
  DateTime? workspace;
  DateTime? file;
  DateTime? desktop;
}

/// Process-local memory of successful contacts. Never persisted, never logs.
class MozeDeviceContactTrace {
  MozeDeviceContactTrace();

  static final MozeDeviceContactTrace instance = MozeDeviceContactTrace();

  final Map<String, _ContactMarks> _marks = {};

  _ContactMarks _for(String key) => _marks.putIfAbsent(key, _ContactMarks.new);

  _ContactMarks? _read(String key) => _marks[key];

  void markContact(String key, DateTime at) {
    if (key.isEmpty) return;
    final marks = _for(key);
    if (marks.contact == null || at.isAfter(marks.contact!)) {
      marks.contact = at;
    }
  }

  void markWorkspaceRead(String key, DateTime at) {
    if (key.isEmpty) return;
    final marks = _for(key);
    if (marks.workspace == null || at.isAfter(marks.workspace!)) {
      marks.workspace = at;
    }
    markContact(key, at);
  }

  void markFileVerified(String key, DateTime at) {
    if (key.isEmpty) return;
    final marks = _for(key);
    if (marks.file == null || at.isAfter(marks.file!)) marks.file = at;
    markContact(key, at);
  }

  void markDesktopConfirmed(String key, DateTime at) {
    if (key.isEmpty) return;
    final marks = _for(key);
    if (marks.desktop == null || at.isAfter(marks.desktop!)) {
      marks.desktop = at;
    }
    markContact(key, at);
  }

  void clear(String key) => _marks.remove(key);

  void retainOnly(Iterable<String> keys) {
    final keep = keys.toSet();
    _marks.removeWhere((key, _) => !keep.contains(key));
  }

  /// Returns contact, workspace-read, file-verified and desktop-confirmed
  /// timestamps for one device key.
  ({
    DateTime? contact,
    DateTime? workspace,
    DateTime? file,
    DateTime? desktop,
  }) marksFor(String key) {
    final marks = _read(key);
    return (
      contact: marks?.contact,
      workspace: marks?.workspace,
      file: marks?.file,
      desktop: marks?.desktop,
    );
  }
}

class MozeDeviceContact {
  const MozeDeviceContact({
    required this.deviceKey,
    required this.onlineConfirmed,
    this.lastContactAt,
    this.pairingValid = true,
    this.workspaceCapability = true,
    this.workspaceConfirmedAt,
    this.workspaceFailed = false,
    this.fileCapability,
    this.fileConfirmedAt,
    this.fileFailed = false,
    this.desktopCapability,
    this.desktopConfirmedAt,
    this.desktopFailed = false,
    this.staleAfter = const Duration(minutes: 2),
  });

  final String deviceKey;
  final bool onlineConfirmed;
  final DateTime? lastContactAt;
  final bool pairingValid;

  /// null means the capability is not advertised either way.
  final bool? workspaceCapability;
  final DateTime? workspaceConfirmedAt;
  final bool workspaceFailed;

  /// false means the grant is known to be off; null means unknown.
  final bool? fileCapability;
  final DateTime? fileConfirmedAt;
  final bool fileFailed;

  /// false means desktop control is known to be off; null means unknown.
  final bool? desktopCapability;
  final DateTime? desktopConfirmedAt;
  final bool desktopFailed;

  final Duration staleAfter;

  static DateTime? millis(Object? value) {
    if (value is int && value > 0 && value < 8640000000000000) {
      return DateTime.fromMillisecondsSinceEpoch(value);
    }
    if (value is num) {
      final millis = value.toInt();
      if (millis > 0 && millis < 8640000000000000) {
        return DateTime.fromMillisecondsSinceEpoch(millis);
      }
    }
    return null;
  }

  bool _fresh(DateTime? at, DateTime now) {
    if (at == null) return false;
    final age = now.difference(at);
    // Tolerate minor clock skew from the peer that issued the timestamp.
    return age <= staleAfter && age >= -staleAfter;
  }

  /// Last successful contact. A live confirmation observed now counts as the
  /// latest contact; otherwise only a recorded receipt timestamp is used.
  DateTime? effectiveLastContact(DateTime now) =>
      onlineConfirmed ? now : lastContactAt;

  MozeFacetStatus status(MozeDeviceFacet facet, DateTime now) {
    if (!pairingValid) {
      return const MozeFacetStatus(MozeFacetState.notAllowed, granted: false);
    }
    switch (facet) {
      case MozeDeviceFacet.online:
        if (onlineConfirmed) {
          return MozeFacetStatus(MozeFacetState.confirmed,
              at: now, granted: true);
        }
        return MozeFacetStatus(MozeFacetState.unverified,
            at: lastContactAt, granted: null);
      case MozeDeviceFacet.workspaceReadable:
        if (workspaceFailed) {
          return MozeFacetStatus(MozeFacetState.failed,
              at: workspaceConfirmedAt, granted: workspaceCapability);
        }
        if (workspaceCapability == false) {
          return const MozeFacetStatus(MozeFacetState.notAllowed,
              granted: false);
        }
        if (_fresh(workspaceConfirmedAt, now)) {
          return MozeFacetStatus(MozeFacetState.confirmed,
              at: workspaceConfirmedAt, granted: true);
        }
        return MozeFacetStatus(MozeFacetState.unverified,
            at: workspaceConfirmedAt, granted: workspaceCapability);
      case MozeDeviceFacet.fileAccessible:
        if (fileFailed) {
          return MozeFacetStatus(MozeFacetState.failed,
              at: fileConfirmedAt, granted: fileCapability);
        }
        if (fileCapability == false) {
          return const MozeFacetStatus(MozeFacetState.notAllowed,
              granted: false);
        }
        if (_fresh(fileConfirmedAt, now)) {
          return MozeFacetStatus(MozeFacetState.confirmed,
              at: fileConfirmedAt, granted: true);
        }
        return MozeFacetStatus(MozeFacetState.unverified,
            at: fileConfirmedAt, granted: fileCapability);
      case MozeDeviceFacet.desktopControllable:
        if (desktopFailed) {
          return MozeFacetStatus(MozeFacetState.failed,
              at: desktopConfirmedAt, granted: desktopCapability);
        }
        if (desktopCapability == false) {
          return const MozeFacetStatus(MozeFacetState.notAllowed,
              granted: false);
        }
        if (_fresh(desktopConfirmedAt, now)) {
          return MozeFacetStatus(MozeFacetState.confirmed,
              at: desktopConfirmedAt, granted: true);
        }
        return MozeFacetStatus(MozeFacetState.unverified,
            at: desktopConfirmedAt, granted: desktopCapability);
    }
  }

  static MozeDeviceContact forComputer(
    Map<String, Object?> computer, {
    Map<String, Object?>? workspace,
    bool workspaceFailed = false,
    MozeDeviceContactTrace? trace,
    required DateTime now,
  }) {
    final key = '${computer['id'] ?? ''}'.trim();
    final marks = trace?.marksFor(key) ??
        (contact: null, workspace: null, file: null, desktop: null);
    final state = '${computer['state'] ?? ''}'.trim();
    final pairingValid = state != 'revoked' && state != 'expired';
    final online = pairingValid && computer['online'] == true;
    final connectedWorkspace =
        workspace != null && workspace['state'] == 'connected';
    final workspaceReadAt = connectedWorkspace
        ? (millis(workspace['readAt']) ?? marks.workspace)
        : marks.workspace;
    final contactAt = online
        ? now
        : (marks.contact ??
            millis(computer['lastContactAt']) ??
            workspaceReadAt);
    bool? desktopCapability;
    final desktop = workspace?['desktop'] ?? computer['desktop'];
    if (desktop is Map &&
        (desktop['ready'] == true ||
            desktop['available'] == true ||
            desktop['running'] == true)) {
      desktopCapability = true;
    }
    return MozeDeviceContact(
      deviceKey: key,
      onlineConfirmed: online,
      lastContactAt: contactAt,
      pairingValid: pairingValid,
      workspaceCapability: pairingValid,
      workspaceConfirmedAt: workspaceReadAt,
      workspaceFailed: workspaceFailed,
      fileCapability: null,
      fileConfirmedAt: marks.file,
      desktopCapability: desktopCapability,
      desktopConfirmedAt: marks.desktop,
    );
  }

  static MozeDeviceContact forPairedPhone({
    required String deviceKey,
    required bool connected,
    required bool pending,
    required DateTime? lastSeenAt,
    required bool capabilitiesConfirmed,
    required bool fileAccess,
    required bool desktopControlAccess,
    required DateTime now,
    bool desktopAvailable = true,
  }) {
    final live = connected && !pending;
    return MozeDeviceContact(
      deviceKey: deviceKey,
      onlineConfirmed: live,
      lastContactAt: live ? now : lastSeenAt,
      pairingValid: true,
      workspaceCapability: true,
      workspaceConfirmedAt: null,
      fileCapability: capabilitiesConfirmed ? fileAccess : null,
      fileConfirmedAt: null,
      desktopCapability: capabilitiesConfirmed
          ? (desktopAvailable ? desktopControlAccess : false)
          : null,
      desktopConfirmedAt: null,
    );
  }
}
