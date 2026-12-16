import 'core/moze_bridge.dart';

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
