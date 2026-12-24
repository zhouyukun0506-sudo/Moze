import 'dart:async';

import 'package:flutter/services.dart';

import 'core/moze_bridge.dart';

/// A delivery callback older than this cannot steal focus or navigate the app.
const int mozeLaunchCallbackMaxAgeMs = 5 * 60 * 1000;

/// Methods pushed by the Android host when its singleTask Flutter activity
/// receives a new intent while this engine is alive.
final StreamController<Map<String, Object?>> mozeLaunchTargetEvents =
    StreamController<Map<String, Object?>>.broadcast();

void handleMozeLaunchMethodCall(MethodCall call) {
  if (call.method != 'launchTargetChanged') return;
  final args = call.arguments;
  if (args is Map) {
    mozeLaunchTargetEvents.add(Map<String, Object?>.from(args));
  }
}

/// A notification or deep-link destination parsed from the host launch target.
///
/// Workspace, device, conversation and message identifiers are explicit and
/// validated here. Conflicting or malformed identifiers return null so a jump
/// never guesses a destination or mixes identities across workspaces.
class MozeLaunchTarget {
  const MozeLaunchTarget._({
    this.eventId,
    this.workspace,
    this.deviceId,
    this.botId,
    this.groupId,
    this.threadId,
    this.messageId,
    this.turnId,
    this.runId,
    this.noticeId,
    this.reminderId,
    this.docId,
    this.docVersionId,
    this.fromNotification = false,
    this.skin,
    this.surface,
    this.page,
    this.settingsPage,
    this.newBot = false,
    this.showWelcome = false,
    this.launchAtMs,
    this.expiresAtMs,
  });

  final String? eventId;

  /// Validated scope: 'local' or 'mac:<macId>'. Null when the launch did not
  /// name a workspace (legacy notifications keep the current workspace).
  final String? workspace;
  final String? deviceId;
  final String? botId;
  final String? groupId;
  final String? threadId;
  final String? messageId;

  /// Exact task-run identifiers recorded by the real notification/task source.
  /// Null means the source did not know them; never inferred from time or list
  /// position. [runId] and [turnId] may both name the same turn-based run.
  final String? turnId;
  final String? runId;
  final String? noticeId;
  final String? reminderId;
  final String? docId;
  final String? docVersionId;

  /// True when the host marked this launch as a notification tap (bot/thread
  /// extras rather than an explicit deep link).
  final bool fromNotification;
  final String? skin;
  final String? surface;
  final String? page;
  final String? settingsPage;
  final bool newBot;
  final bool showWelcome;
  final int? launchAtMs;
  final int? expiresAtMs;

  bool isExpiredAt(
    int nowMs, {
    int maxAgeMs = mozeLaunchCallbackMaxAgeMs,
  }) {
    final explicitExpiry = expiresAtMs;
    if (explicitExpiry != null) return nowMs > explicitExpiry;
    final launchedAt = launchAtMs;
    return launchedAt != null && nowMs - launchedAt > maxAgeMs;
  }

  bool get hasExplicitRoute =>
      botId != null ||
      groupId != null ||
      threadId != null ||
      reminderId != null ||
      docId != null ||
      newBot ||
      surface != null ||
      page != null ||
      settingsPage != null;

  bool get opensConversation =>
      botId != null || groupId != null || threadId != null;

  String? get effectiveRunId => runId ?? turnId;

  /// A task target with a run/notice opens the task detail centered on that
  /// run instead of a chat message.
  bool get opensTaskRun =>
      threadId != null && (runId != null || turnId != null || noticeId != null);

  /// Notification from an older client/server with only bot/thread ids: it
  /// opens the conversation's run picker and says it did not record the run.
  bool get isLegacyNotification =>
      fromNotification &&
      threadId != null &&
      !opensTaskRun &&
      messageId == null;

  String? get macId => workspace != null && workspace!.startsWith('mac:')
      ? workspace!.substring(4)
      : null;

  static final _control = RegExp(r'[\x00-\x1f\x7f]');

  static String? _valid(Object? value, {int max = 200}) {
    if (value is! String) return null;
    final trimmed = value.trim();
    if (trimmed.isEmpty || trimmed.length > max) return null;
    if (_control.hasMatch(trimmed)) return null;
    return trimmed;
  }

  static MozeLaunchTarget? parse(Object? raw) {
    if (raw is! Map) return null;
    var invalid = false;
    String? id(String key, {int max = 200}) {
      final value = raw[key];
      if (value == null) return null;
      if (value is! String) {
        invalid = true;
        return null;
      }
      final trimmed = value.trim();
      if (trimmed.isEmpty) return null;
      final clean = _valid(trimmed, max: max);
      if (clean == null) {
        invalid = true;
        return null;
      }
      return clean;
    }

    final eventId = id('eventId', max: 120);
    final botId = id('botId');
    final groupId = id('groupId');
    final threadId = id('threadId');
    final messageId = id('messageId');
    final turnId = id('turnId');
    final runId = id('runId');
    final noticeId = id('noticeId');
    final reminderId = id('reminderId');
    final docId = id('docId');
    final docVersionId = id('docVersionId');
    final fromNotification = raw['fromNotification'] == true;
    final skin = id('skin', max: 80);
    final surface = id('surface', max: 80);
    final page = id('page', max: 80);
    final settingsPage = id('settingsPage', max: 80);
    final deviceId = id('deviceId', max: 80);
    final workspaceMode = id('workspaceMode', max: 16)?.toLowerCase();
    final workspaceRaw = id('workspace', max: 120);
    final workspaceIdRaw = id('workspaceId', max: 120);
    int? timestamp(String key) {
      final value = raw[key];
      if (value == null) return null;
      if (value is! num || !value.isFinite || value < 0) {
        invalid = true;
        return null;
      }
      return value.toInt();
    }

    final launchAtMs = timestamp('launchAtMs');
    final expiresAtMs = timestamp('expiresAtMs');
    if (invalid) return null;
    if (workspaceMode != null &&
        workspaceMode != 'local' &&
        workspaceMode != 'mac') {
      return null;
    }
    // A destination belongs to exactly one conversation owner.
    if (botId != null && groupId != null) return null;
    // A message, run, turn or notice cannot be located without its conversation.
    if ((messageId != null ||
            turnId != null ||
            runId != null ||
            noticeId != null) &&
        docId == null &&
        botId == null &&
        groupId == null &&
        threadId == null) {
      return null;
    }
    // A task run and its turn must agree when both are supplied; conflicting
    // identifiers are rejected instead of picking one or falling back.
    if (runId != null && turnId != null && runId != turnId) return null;

    String? workspace;
    void assign(String scope) {
      if (workspace != null && workspace != scope) {
        invalid = true;
      } else {
        workspace = scope;
      }
    }

    if (workspaceRaw != null) {
      if (workspaceRaw == 'local') {
        if (workspaceMode == 'mac') {
          invalid = true;
        } else {
          assign('local');
        }
      } else if (workspaceRaw.startsWith('mac:')) {
        final mention = workspaceRaw.substring(4);
        if (workspaceMode == 'local' ||
            !WorkspaceScope._macId.hasMatch(mention)) {
          invalid = true;
        } else {
          assign('mac:$mention');
        }
      } else if (workspaceMode != 'local' &&
          WorkspaceScope._macId.hasMatch(workspaceRaw)) {
        assign('mac:$workspaceRaw');
      } else {
        invalid = true;
      }
    }
    if (workspaceIdRaw != null) {
      if (workspaceIdRaw == 'local') {
        if (workspaceMode == 'mac') {
          invalid = true;
        } else {
          assign('local');
        }
      } else if (WorkspaceScope._macId.hasMatch(workspaceIdRaw) &&
          workspaceMode != 'local') {
        assign('mac:$workspaceIdRaw');
      } else {
        invalid = true;
      }
    }
    if (workspaceMode == 'mac' && workspace == null && deviceId == null) {
      invalid = true;
    }
    if (deviceId != null) {
      if (!WorkspaceScope._macId.hasMatch(deviceId)) {
        // A local device label is only accepted inside an explicit local scope.
        if (workspace != 'local' || workspaceMode != 'local') invalid = true;
      } else if (workspace == null) {
        if (workspaceMode == 'local') {
          invalid = true;
        } else {
          workspace = 'mac:$deviceId';
        }
      } else if (workspace!.startsWith('mac:') &&
          workspace != 'mac:$deviceId') {
        // Workspace and device disagree: never route across identities.
        invalid = true;
      }
    }
    if (invalid) return null;
    return MozeLaunchTarget._(
      eventId: eventId,
      workspace: workspace,
      deviceId: deviceId,
      botId: botId,
      groupId: groupId,
      threadId: threadId,
      messageId: messageId,
      turnId: turnId,
      runId: runId,
      noticeId: noticeId,
      reminderId: reminderId,
      docId: docId,
      docVersionId: docVersionId,
      fromNotification: fromNotification,
      skin: skin,
      surface: surface,
      page: page,
      settingsPage: settingsPage,
      newBot: raw['newBot'] == true,
      showWelcome: raw['showWelcome'] == true,
      launchAtMs: launchAtMs,
      expiresAtMs: expiresAtMs,
    );
  }
}

/// A workspace selection, not a connectivity claim. On Android "connected"
/// means a credential exists. Only a live request establishes availability.
class WorkspaceTicket {
  const WorkspaceTicket._(
      this.computerId, this.label, this._epoch, this.nativeEpoch);

  final String? computerId;
  final String label;
  final int _epoch;
  final int? nativeEpoch;
  bool get isLocal => computerId == null;
  String get scope => isLocal ? 'local' : 'mac:$computerId';
  bool get isCurrent =>
      _epoch == WorkspaceScope.epoch && !WorkspaceScope.switching;

  /// Check after each picker, confirmation or native operation. A change back
  /// to the original device still belongs to a different visit.
  Future<bool> verify() async {
    if (!isCurrent) return false;
    final observed = await WorkspaceScope.capture();
    return isCurrent &&
        observed != null &&
        observed.scope == scope &&
        observed.nativeEpoch == nativeEpoch;
  }
}

abstract final class WorkspaceScope {
  static int _epoch = 0;
  static String? _pinned;
  static int? _revision;

  static Object? _owner;

  /// Claim the primary shell synchronously before it launches its first
  /// request. Flutter may mount its replacement before disposing the old
  /// shell in the same frame; only the current owner can clear the scope.
  static Object acquire() {
    final owner = Object();
    _owner = owner;
    _resetVisit();
    return owner;
  }

  static bool owns(Object? owner) => owner != null && identical(owner, _owner);

  static void pin(Object? owner, WorkspaceTicket ticket) {
    if (!owns(owner)) return;
    _pinned = ticket.scope;
    _revision = ticket.nativeEpoch;
  }

  static void release(Object owner) {
    if (!owns(owner)) return;
    _owner = null;
    _resetVisit();
  }

  static void _resetVisit() {
    _pinned = null;
    _revision = null;
    _switching = false;
    _epoch++;
  }

  static bool accepts(WorkspaceTicket? ticket) =>
      ticket != null &&
      (_pinned == null ||
          (_pinned == ticket.scope && _revision == ticket.nativeEpoch));

  static bool _switching = false;
  static int get epoch => _epoch;
  static bool get switching => _switching;

  /// Last scope pinned by the owned primary shell. Display/grouping hint for
  /// local metadata (for example handoff history); never authorization.
  static String? get pinnedScope => _pinned;
  static final _macId = RegExp(r'^[A-Za-z0-9_-]{1,80}$');

  /// One transition per Flutter engine. Fence on intent, even on failure.
  static int beginSwitch() {
    _switching = true;
    return ++_epoch;
  }

  static void endSwitch(int transition) {
    if (_epoch != transition || !_switching) return;
    _switching = false;
    _epoch++;
  }

  static WorkspaceTicket? parse(Object? state) {
    if (state is! Map || state['workspaceSwitching'] == true) return null;
    final revision = state['workspaceEpoch'];
    if (revision != null && (revision is! int || revision < 0)) return null;
    final id = state['id'];
    final local = state['mode'] == 'local';
    if (local) {
      if (id != null && id != '') return null;
    } else if (state['mode'] != 'mac' ||
        id is! String ||
        !_macId.hasMatch(id)) {
      return null;
    }
    final title = state['label'];
    final label = title is String && title.trim().isNotEmpty
        ? title.trim()
        : local
            ? 'This device'
            : 'Mac · $id';
    return WorkspaceTicket._(
        local ? null : id as String, label, _epoch, revision as int?);
  }

  static Future<WorkspaceTicket?> capture() async {
    if (_switching) return null;
    final issued = _epoch;
    final state = await MozeWorkspaceApi.getActiveWorkspace()
        .timeout(const Duration(seconds: 5), onTimeout: () => null);
    if (_epoch != issued || _switching) return null;
    final ticket = parse(state);
    return accepts(ticket) ? ticket : null;
  }
}

/// UI state only: never cache a workspace's data as a substitute for a live
/// response. File paths, selections and recent files live in the file pane.
class WorkspacePosition {
  const WorkspacePosition({
    this.tab = 0,
    this.navId = 'home',
    this.section = 'boards',
    this.query = '',
    this.filter = 'all',
    this.inboxFilter = 'all',
    this.tasksFilter = 'all',
    this.expanded = false,
    this.projects = false,
  });
  final int tab;
  final String navId, section, query, filter, inboxFilter, tasksFilter;
  final bool expanded, projects;
}
