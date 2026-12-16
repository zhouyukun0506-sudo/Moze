part of 'paired_phone_workspace.dart';

// Inline phone content is a separate data domain. A verified phone identity,
// live heartbeat, current grant and fresh, allowlisted index are ALL required.
// Never put a phone thread into the Mac's local chat route, even if IDs match.
typedef _PhoneRoom = ({String device, String grant, String bot, String thread});
typedef _PhoneLease = ({String grant, int expiry, bool progress});
typedef _CachedRoom = ({String revision, _Chat chat, DateTime verifiedAt});

enum _PhoneLink {
  checking,
  live,
  offline,
  needsGrant,
  expired,
  removed,
  noIndex,
  unavailable,
  hidden
}

String _phoneStatus(BuildContext context, _PhoneLink state) {
  String t(String en, String zh) => mozeT(context, en, zh);
  return switch (state) {
    _PhoneLink.checking => t('Connecting…', '正在连接…'),
    _PhoneLink.live => t('Phone connected', '手机已连接'),
    _PhoneLink.offline => t('Phone offline', '手机已离线'),
    _PhoneLink.needsGrant =>
      t('Enable chat sharing on your phone', '请在手机授权会话协同'),
    _PhoneLink.expired => t('Chat access expired', '会话授权已过期'),
    _PhoneLink.removed => t('This phone is no longer paired', '这台手机已解除配对'),
    _PhoneLink.noIndex => t('Waiting for conversations', '等待手机同步会话'),
    _PhoneLink.unavailable => t('Phone data unavailable', '手机数据暂不可用'),
    _PhoneLink.hidden => t('Sharing paused', '协同已暂停'),
  };
}

class MozeInlinePhoneController extends ChangeNotifier
    with WidgetsBindingObserver {
  MozeInlinePhoneController() {
    WidgetsBinding.instance.addObserver(this);
    final state = WidgetsBinding.instance.lifecycleState;
    _hidden = state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached;
    _focused = state == null || state == AppLifecycleState.resumed;
  }

  Timer? _refresh, _deadlineTimer;
  bool _disposed = false, _hidden = false, _focused = true;
  // Memory only. No global static cache, raw tool data, or uncommitted
  // generation survives a grant, pairing, workspace or visibility change.
  final _recent = <_PhoneRoom, _CachedRoom>{};
  bool _canProgress = false;

  _CachedRoom? _previewFor(_PhoneRoom room, int visit) {
    if (!_canProgress || !_focused || !_bound(room, visit)) return null;
    final cached = _recent.remove(room);
    if (cached == null) return null;
    final age = DateTime.now().difference(cached.verifiedAt);
    if (age.isNegative || age >= const Duration(seconds: 30)) return null;
    return cached;
  }

  void _rememberRoom(_PhoneRoom room, int visit, _Chat chat, String? revision) {
    if (!_bound(room, visit)) return;
    _recent.remove(room);
    if (!_canProgress ||
        !_focused ||
        revision == null ||
        chat.messages.fold<int>(0, (n, m) => n + m.text.length) > 256 * 1024) {
      return;
    }
    if (_recent.length >= 4) _recent.remove(_recent.keys.first);
    _recent[room] =
        (revision: revision, chat: chat, verifiedAt: DateTime.now());
  }

  String? _device, _grant;
  String _label = '';
  int _epoch = 0, _generation = 0, _serial = 0, _visit = 0;
  int _validTo = 0;
  _PhoneLink _state = _PhoneLink.checking;
  List<PairedPhoneRow> _rows = const [];
  _PhoneRoom? _selection;
  String? _assistant, _focusMessage;
  List<Map<String, Object?>> _projection = const [];
  final _edits =
      <_PhoneRoom, ({String text, String original, bool conflict})>{};
  final _queues = <_PhoneRoom, PhoneDeliveryQueue>{};
  final _macEdits = <(_PhoneRoom, String, String), TextEditingValue>{};
  bool get _current =>
      !_disposed &&
      !_hidden &&
      _device != null &&
      !WorkspaceScope.switching &&
      _epoch == WorkspaceScope.epoch;
  bool get _live =>
      _current &&
      _state == _PhoneLink.live &&
      _grant != null &&
      DateTime.now().millisecondsSinceEpoch < _validTo;
  Future<bool> Function()? _save;
  Future<bool> flushEdits() async {
    final save = _save, visit = _visit;
    if (!_live || save == null) return false;
    return await save() && _live && _visit == visit && identical(save, _save);
  }

  // Display-only projections. No names or read flags survive grant loss,
  // lifecycle hiding or selection of another phone.
  bool get viewingPhone =>
      _current && (_selection != null || _assistant != null);
  String? get activePhoneLabel => _live && _label.isNotEmpty ? _label : null;
  PairedPhoneRow? desktopThread(
      String device, String grant, String bot, String thread) {
    if (!_live || grant != _grant || device != _device) return null;
    return _rows
        .where((row) =>
            row.kind == 'thread' &&
            row.deviceId == device &&
            row.botId == bot &&
            row.id == thread)
        .firstOrNull;
  }

  ({bool busy, int? stamp})? _progressBadge;

  bool _displayBusy(PairedPhoneRow row) {
    final badge = _progressBadge, room = _selection;
    if (room != null &&
        _canProgress &&
        badge != null &&
        _bound(room, _visit) &&
        _belongs(row, room) &&
        row.updatedAt == badge.stamp) return badge.busy;
    return row.busy;
  }

  // Presentation only: do not promote a read receipt, mutate a snapshot or
  // update another visit from a late frame. A newer snapshot takes priority.
  void _showProgress(_PhoneRoom room, int visit, int? stamp, bool? busy) {
    if (!_bound(room, visit) || !_canProgress) return;
    final row = selectedThread!;
    if (row.updatedAt != stamp) return;
    final before = _displayBusy(row);
    _progressBadge = busy == null ? null : (busy: busy, stamp: stamp);
    if (_displayBusy(row) != before) notifyListeners();
  }

  String? _lastVisibleId;
  void _rememberVisible(_PhoneRoom room, int visit, String? id) {
    if (id != null && _bound(room, visit) && _focused) _lastVisibleId = id;
  }

  bool get hasChat => _selection != null;
  String? get grantId => _live ? _grant : null;
  String? get deviceId => _device;
  PairedPhoneRow? get selectedThread {
    final room = _selection;
    if (!_live ||
        room == null ||
        room.grant != _grant ||
        room.device != _device) {
      return null;
    }
    return _rows.where((r) => _belongs(r, room)).firstOrNull;
  }

  bool _belongs(PairedPhoneRow r, _PhoneRoom room) =>
      r.kind == 'thread' &&
      r.id == room.thread &&
      r.botId == room.bot &&
      r.deviceId == room.device;
  bool _bound(_PhoneRoom room, int visit) =>
      !_disposed &&
      _visit == visit &&
      _selection == room &&
      selectedThread != null;
  List<Map<String, Object?>> visibleMessages() =>
      _focused && selectedThread != null ? _projection : const [];

  void _forgetContent({bool dropEdits = true}) {
    // Remember only an identifier for a transport interruption. Never
    // retain a transcript in the hidden/expired state or across grants.
    if (!dropEdits && _selection != null) _focusMessage ??= _lastVisibleId;
    _progressBadge = null;
    _lastVisibleId = null;
    _canProgress = false;
    _recent.clear();
    _projection = const [];
    _save = null;
    _rows = const [];
    _label = '';
    _validTo = 0;
    _deadlineTimer?.cancel();
    // Hidden apps may resume before Flutter paints the hidden tree. A new
    // visit invalidates late receipts and rebinds the editor's save hook
    // even if the same phone, grant and thread remain selected.
    _visit++;
    if (dropEdits) {
      _edits.clear();
      _macEdits.clear();
      _assistant = null;
      _focusMessage = null;
      _selection = null;
      _grant = null;
    }
  }

  // Only revoke persisted pending items when the authority has actually
  // ended. A dropped Wi-Fi connection is not evidence of revocation.
  void _revokeQueues() {
    for (final entry in _queues.values) {
      unawaited(entry.clear().catchError((_) {}));
    }
    _queues.clear();
  }

  void selectDevice(String? id) {
    if (_disposed) return;
    if (id != null && !_id.hasMatch(id)) id = null;
    if (_device == id && _epoch == WorkspaceScope.epoch) {
      if (id != null) unawaited(refresh());
      return;
    }
    _generation++;
    _serial++;
    _epoch = WorkspaceScope.epoch;
    _refresh?.cancel();
    _forgetContent();
    _queues.clear();
    _device = id;
    _state = _PhoneLink.checking;
    notifyListeners();
    if (id != null && !_hidden) unawaited(refresh());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_disposed) return;
    _focused = state == AppLifecycleState.resumed;
    final hidden = state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached;
    if (_hidden == hidden) {
      // Keep a frame pending across the inactive -> hidden transition. The
      // phone pane paints its cleared state before backgrounding; once hidden,
      // Flutter stops scheduling frames.
      if (state == AppLifecycleState.inactive && _device != null) {
        SchedulerBinding.instance.scheduleFrame();
      }
      if (_focused && _device != null) unawaited(refresh());
      return;
    }
    _hidden = hidden;
    if (_device == null) return;
    _generation++;
    _serial++;
    _refresh?.cancel();
    if (hidden) {
      _forgetContent(dropEdits: false);
      _state = _PhoneLink.hidden;
      notifyListeners();
    } else {
      unawaited(refresh());
    }
  }

  @override
  void dispose() {
    _disposed = true;
    WidgetsBinding.instance.removeObserver(this);
    _refresh?.cancel();
    _forgetContent();
    _queues.clear();
    super.dispose();
  }

  static Future<_PhoneLease> _leaseFor(String id,
      {String scope = 'chat'}) async {
    final live = await mozeFrontendChannel.invokeMapMethod<String, Object?>(
        'getPhoneRelayState', {'id': id}).timeout(_deadline);
    return _parseLease(id, live, scope);
  }

  static _PhoneLease _parseLease(String id, _Body? live, String scope) {
    if (live == null ||
        live['v'] is! int ||
        live['v'] != 1 ||
        live['deviceId'] != id) {
      throw _PhoneLink.unavailable;
    }
    if (live['paired'] == false) throw _PhoneLink.removed;
    if (live['connected'] != true) throw _PhoneLink.offline;
    final grant = live['grantId'],
        scopes = live['scopes'],
        expiry = live['expiresAt'];
    if (live['delegated'] != true ||
        scopes is! List ||
        !scopes.contains(scope)) {
      throw _PhoneLink.needsGrant;
    }
    if (grant is! String ||
        !_ticketPattern.hasMatch(grant) ||
        expiry is! int ||
        expiry <= 0 ||
        scopes.any((s) => s is! String)) {
      throw _PhoneLink.unavailable;
    }
    if (expiry <= DateTime.now().millisecondsSinceEpoch) {
      throw _PhoneLink.expired;
    }
    if (live.containsKey('progress') && live['progress'] is! bool) {
      throw _PhoneLink.unavailable;
    }
    return (grant: grant, expiry: expiry, progress: live['progress'] == true);
  }

  // A receipt must never be applied after expiry, re-pair, or a downgrade.
  Future<void> _validate(_PhoneRoom room, int visit,
      {bool requireProgress = false}) async {
    // Losing a visit (navigation or index rotation) is not a phone refusal.
    // Never dispatch here; only a new bound visit can recheck this grant.
    if (!_bound(room, visit)) throw PhoneDeliveryException(retryable: true);
    try {
      final live = await _leaseFor(room.device);
      if (!_bound(room, visit)) throw PhoneDeliveryException(retryable: true);
      if (room.grant != live.grant) {
        _deny(_PhoneLink.needsGrant);
        throw PhoneDeliveryException(retryable: false);
      }
      if (requireProgress && (!live.progress || !_canProgress)) {
        throw _PhoneLink.unavailable;
      }
    } on _PhoneLink catch (state) {
      if (_bound(room, visit)) _deny(state);
      throw PhoneDeliveryException(retryable: state == _PhoneLink.offline);
    } on PhoneDeliveryException {
      rethrow;
    } catch (_) {
      if (_bound(room, visit)) _deny(_PhoneLink.offline);
      throw PhoneDeliveryException(retryable: true);
    }
  }

  void _deny(_PhoneLink state) {
    if (_disposed) return;
    // Invalidating a visit also fences a refresh that started before a
    // definitive denial. A late snapshot may not resurrect its grant.
    _serial++;
    _refresh?.cancel();
    if (_current) {
      _refresh = Timer(const Duration(seconds: 6), () => unawaited(refresh()));
    }
    final was = _state;
    final revoked = state == _PhoneLink.expired ||
        state == _PhoneLink.removed ||
        state == _PhoneLink.needsGrant;
    if (revoked) _revokeQueues();
    _forgetContent(dropEdits: revoked);
    _state = state;
    if (was != state || revoked) notifyListeners();
  }

  /// Refresh the list without erasing a live editor for every snapshot ID
  /// rotation. A new grant, unlike a new snapshot, starts a distinct visit.
  Future<void> refresh() async {
    final device = _device;
    if (device == null || !_current) return;
    final generation = _generation, serial = ++_serial;
    _refresh?.cancel();
    bool current() =>
        _current &&
        _generation == generation &&
        _serial == serial &&
        _device == device;
    try {
      final peers = await _paired(lightweight: true);
      if (!current()) return;
      final peer = peers.where((p) => p.id == device).firstOrNull;
      if (peer == null) throw _PhoneLink.removed;
      final lease = await _leaseFor(device);
      if (!current()) return;
      final snapshot = await _snapshot(device);
      if (!current()) return;
      if (snapshot == null) throw _PhoneLink.noIndex;
      final fresh = await _leaseFor(device);
      if (!current()) return;
      if (lease.grant != fresh.grant) throw _PhoneLink.needsGrant;
      final now = DateTime.now().millisecondsSinceEpoch;
      final expiry = [
        lease.expiry,
        fresh.expiry,
        snapshot.expiresAt.millisecondsSinceEpoch,
        now + 10000
      ].reduce((a, b) => a < b ? a : b);
      if (expiry <= now) {
        throw expiry == lease.expiry || expiry == fresh.expiry
            ? _PhoneLink.expired
            : _PhoneLink.noIndex;
      }
      final bots = {
        for (final row in snapshot.rows)
          if (row.kind == 'bot' && (row.botId == row.id || row.botId == null))
            row.id
      };
      final safe = snapshot.rows
          .where((r) =>
              r.kind == 'bot' ? bots.contains(r.id) : bots.contains(r.botId))
          .toList();
      final rotate = _grant != null && _grant != lease.grant;
      if (rotate) {
        _revokeQueues();
        _forgetContent();
      }
      final room = _selection;
      if (room != null && !safe.any((r) => _belongs(r, room))) {
        // The snapshot is bounded; an omitted row is not proof of deletion.
        // Fence this visit, hide content and suspend its original scoped queue.
        // Only revoke/expiry/rotation may retire that queue and forget edits.
        _resetChoice();
      }
      if (_assistant != null && !bots.contains(_assistant)) _assistant = null;
      final supported = lease.progress && fresh.progress;
      if (!supported) {
        _recent.clear();
        _progressBadge = null;
      }
      _recent.removeWhere((room, _) => !safe.any((r) => _belongs(r, room)));
      final changed = rotate ||
          _canProgress != supported ||
          _state != _PhoneLink.live ||
          _label != peer.name ||
          safe.length != _rows.length ||
          safe.indexed.any((item) {
            final a = _rows[item.$1], b = item.$2;
            return a.id != b.id ||
                a.kind != b.kind ||
                a.title != b.title ||
                a.botId != b.botId ||
                a.unread != b.unread ||
                a.busy != b.busy ||
                a.updatedAt != b.updatedAt;
          });
      _canProgress = supported;
      _rows = List.unmodifiable(safe);
      _state = _PhoneLink.live;
      _grant = lease.grant;
      _label = peer.name;
      _validTo = expiry;
      _deadlineTimer?.cancel();
      _deadlineTimer = Timer(Duration(milliseconds: expiry - now), () {
        if (_disposed || _generation != generation || _validTo != expiry) {
          return;
        }
        _deny(expiry == lease.expiry || expiry == fresh.expiry
            ? _PhoneLink.expired
            : _PhoneLink.noIndex);
      });
      if (changed) notifyListeners();
    } on _PhoneLink catch (reason) {
      if (current()) _deny(reason);
    } on _Unavailable catch (reason) {
      if (current()) {
        _deny(switch (reason) {
          _Unavailable.removed => _PhoneLink.removed,
          _Unavailable.expired => _PhoneLink.noIndex,
          _ => _PhoneLink.unavailable,
        });
      }
    } catch (_) {
      if (current()) _deny(_PhoneLink.offline);
    } finally {
      if (current()) {
        _refresh =
            Timer(Duration(seconds: _state == _PhoneLink.live ? 3 : 6), () {
          unawaited(refresh());
        });
      }
    }
  }

  bool openRow(PairedPhoneRow candidate) {
    if (!_live || candidate.deviceId != _device) return false;
    // Snapshot rotation may change timestamps, not the identity of the row.
    final current = _rows
        .where((r) =>
            r.id == candidate.id &&
            r.botId == candidate.botId &&
            r.kind == candidate.kind &&
            r.snapshotId == candidate.snapshotId)
        .firstOrNull;
    if (current == null) return false;
    if (current.kind == 'bot') {
      final choices = _threadsOf(current.id);
      if (choices.isEmpty) {
        _resetChoice();
        _assistant = current.id;
        notifyListeners();
        return true;
      }
      return openThread(
          deviceId: current.deviceId,
          botId: current.id,
          threadId: choices.first.id);
    }
    final bot = current.botId;
    if (bot == null) return false;
    return openThread(
        deviceId: current.deviceId, botId: bot, threadId: current.id);
  }

  List<PairedPhoneRow> _threadsOf(String? botId) => _rows
      .where((r) => r.kind == 'thread' && (botId == null || r.botId == botId))
      .toList()
    ..sort((a, b) => (b.updatedAt ?? 0).compareTo(a.updatedAt ?? 0));

  bool openThread(
      {required String deviceId,
      required String botId,
      required String threadId,
      String? messageId}) {
    if (!_live ||
        deviceId != _device ||
        !_rows.any((r) =>
            r.kind == 'thread' && r.id == threadId && r.botId == botId)) {
      return false;
    }
    final room =
        (device: deviceId, grant: _grant!, bot: botId, thread: threadId);
    if (room == _selection && _focusMessage == messageId) return true;
    _resetChoice();
    _selection = room;
    _focusMessage = messageId;
    notifyListeners();
    return true;
  }

  bool openSearchResult(Map<String, Object?> item) {
    final bot = item['botId'],
        thread = item['threadId'],
        message = item['messageId'];
    if (!_live ||
        item['deviceId'] != _device ||
        item['grantId'] != _grant ||
        bot is! String ||
        thread is! String ||
        message is! String ||
        !_id.hasMatch(message)) {
      return false;
    }
    return openThread(
        deviceId: _device!, botId: bot, threadId: thread, messageId: message);
  }

  void _resetChoice() {
    _progressBadge = null;
    _lastVisibleId = null;
    _visit++;
    _save = null;
    _selection = null;
    _assistant = null;
    _focusMessage = null;
    _projection = const [];
  }

  void closeChat() {
    if (_disposed || (_selection == null && _assistant == null)) return;
    _recent.remove(_selection);
    _resetChoice();
    notifyListeners();
  }
}

/// The sidebar is a child of the existing ListView, not another navigator.
/// It exposes a bounded initial set so local tools stay within easy reach.
class MozeInlinePhoneSidebar extends StatefulWidget {
  const MozeInlinePhoneSidebar(
      {required this.controller,
      required this.onOpen,
      required this.onManage,
      super.key});
  final MozeInlinePhoneController controller;
  final VoidCallback onOpen, onManage;
  @override
  State<MozeInlinePhoneSidebar> createState() => _MozeInlinePhoneSidebarState();
}

class _MozeInlinePhoneSidebarState extends State<MozeInlinePhoneSidebar> {
  bool _all = false;
  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final colors = Theme.of(context).colorScheme;
    String t(String en, String zh) => mozeT(context, en, zh);
    return ListenableBuilder(
        listenable: c,
        builder: (context, _) {
          if (c._device == null || c._hidden) return const SizedBox.shrink();
          final bots = c._rows.where((r) => r.kind == 'bot').toList();
          final threads = c._threadsOf(null);
          final grant = c.grantId;
          final live = c._live;
          Widget heading(String text) => Padding(
              padding: const EdgeInsets.fromLTRB(10, 12, 8, 4),
              child: Text(text,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyle.caption1
                      .of(context, emphasized: true)
                      .copyWith(color: colors.onSurfaceVariant)));
          Widget row(PairedPhoneRow info) {
            final isBot = info.kind == 'bot';
            final selected = isBot
                ? c._assistant == info.id
                : c.selectedThread?.id == info.id;
            final shape = AppShape.all(10);
            final unread = t('Unread', '未读');
            final busy = t('Running', '运行中');
            final running = c._displayBusy(info);
            return Builder(builder: (anchor) {
              PairedPhoneRow? current() {
                if (!mounted ||
                    !anchor.mounted ||
                    !c._live ||
                    grant != c.grantId ||
                    c._device != info.deviceId ||
                    ModalRoute.isCurrentOf(anchor) == false) {
                  return null;
                }
                return c._rows
                    .where((r) =>
                        r.kind == info.kind &&
                        r.id == info.id &&
                        r.botId == info.botId)
                    .firstOrNull;
              }

              void open() {
                final hit = current();
                if (hit != null && c.openRow(hit)) widget.onOpen();
              }

              Future<void> menu([Offset? position]) async {
                if (current() == null) return;
                final choice = await showMozeAnchoredMenu<String>(
                  context: anchor,
                  globalPosition: position,
                  requestFocus: true,
                  items: [
                    PopupMenuItem(
                        value: 'open',
                        child: Text(isBot
                            ? t('Open assistant', '打开助手')
                            : t('Open conversation', '打开对话'))),
                    PopupMenuItem(
                        value: 'copy', child: Text(t('Copy title', '复制标题'))),
                  ],
                );
                if (current() == null) return;
                if (choice == 'open') {
                  open();
                } else if (choice == 'copy') {
                  await c.refresh();
                  final row = current();
                  if (row != null && row.title == info.title) {
                    await Clipboard.setData(ClipboardData(text: row.title));
                  }
                }
              }

              return CallbackShortcuts(
                  bindings: {
                    const SingleActivator(LogicalKeyboardKey.f10,
                        shift: true,
                        includeRepeats: false): () => unawaited(menu()),
                    const SingleActivator(LogicalKeyboardKey.contextMenu,
                        includeRepeats: false): () => unawaited(menu()),
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Semantics(
                      button: true,
                      selected: selected,
                      label: [if (info.unread) unread, if (running) busy]
                          .join(' · '),
                      child: FocusRing(
                          shape: shape,
                          child: Material(
                            animationDuration:
                                MediaQuery.disableAnimationsOf(context)
                                    ? Duration.zero
                                    : const Duration(milliseconds: 150),
                            color: selected
                                ? colors.onSurface.withValues(alpha: .08)
                                : Colors.transparent,
                            shape: shape,
                            child: InkWell(
                              key: ValueKey((
                                'inline-phone',
                                info.deviceId,
                                info.kind,
                                info.id
                              )),
                              customBorder: shape,
                              splashFactory: NoSplash.splashFactory,
                              overlayColor: WidgetStateProperty.fromMap({
                                WidgetState.pressed:
                                    colors.onSurface.withValues(alpha: .06),
                                WidgetState.focused:
                                    colors.onSurface.withValues(alpha: .1),
                                WidgetState.hovered:
                                    colors.onSurface.withValues(alpha: .04),
                                WidgetState.any: Colors.transparent,
                              }),
                              onTap: open,
                              onSecondaryTapUp: (e) =>
                                  unawaited(menu(e.globalPosition)),
                              onLongPress: () => unawaited(menu()),
                              child: Tooltip(
                                message: info.title,
                                excludeFromSemantics: true,
                                triggerMode: TooltipTriggerMode.manual,
                                child: ConstrainedBox(
                                  constraints:
                                      const BoxConstraints(minHeight: 44),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 10, vertical: 5),
                                    child: Row(children: [
                                      SizedBox(
                                          width: 24,
                                          child: Center(
                                              child: AppIcon(
                                                  isBot
                                                      ? Icons.smart_toy_outlined
                                                      : Icons
                                                          .chat_bubble_outline,
                                                  color: selected
                                                      ? colors.primary
                                                      : colors.onSurfaceVariant,
                                                  size: isBot ? 20 : 18))),
                                      const SizedBox(width: 12),
                                      Expanded(
                                          child: Text(info.title,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: AppTextStyle.subheadline
                                                  .of(context,
                                                      emphasized: selected ||
                                                          info.unread))),
                                      if (running)
                                        Padding(
                                            padding: const EdgeInsetsDirectional
                                                .only(start: 6),
                                            child: Tooltip(
                                                message: busy,
                                                child: AppIcon(Icons.schedule,
                                                    size: 14,
                                                    color: colors
                                                        .onSurfaceVariant))),
                                      if (info.unread)
                                        Padding(
                                            padding: const EdgeInsetsDirectional
                                                .only(start: 6),
                                            child: Tooltip(
                                                message: unread,
                                                child: Container(
                                                    key: ValueKey((
                                                      'inline-unread',
                                                      info.kind,
                                                      info.id
                                                    )),
                                                    width: 7,
                                                    height: 7,
                                                    decoration: BoxDecoration(
                                                        color: colors.primary,
                                                        shape:
                                                            BoxShape.circle)))),
                                    ]),
                                  ),
                                ),
                              ),
                            ),
                          )),
                    ),
                  ));
            });
          }

          return MozeDeskSection(
              key: ValueKey(('phone-sidebar-section', c._device)),
              name: 'phone',
              active: c.viewingPhone,
              title: c.activePhoneLabel ?? t('Phone', '手机'),
              icon: Icons.smartphone_outlined,
              actions: [
                IconButton(
                    key: const ValueKey('inline-phone-refresh'),
                    constraints:
                        const BoxConstraints.tightFor(width: 44, height: 44),
                    padding: EdgeInsets.zero,
                    tooltip: t('Refresh phone', '刷新手机状态'),
                    onPressed: () => unawaited(c.refresh()),
                    icon: const AppIcon(Icons.refresh, size: 16)),
                IconButton(
                    key: const ValueKey('inline-phone-manage'),
                    constraints:
                        const BoxConstraints.tightFor(width: 44, height: 44),
                    padding: EdgeInsets.zero,
                    tooltip: t('Manage phone', '管理手机'),
                    onPressed: widget.onManage,
                    icon: const AppIcon(Icons.more_horiz, size: 16)),
              ],
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (c._state == _PhoneLink.checking)
                      const _PhoneProjectionSkeleton(),
                    if (!live)
                      Padding(
                          padding: const EdgeInsets.fromLTRB(10, 0, 6, 6),
                          child: Text(_phoneStatus(context, c._state),
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                              style: AppTextStyle.caption1
                                  .of(context)
                                  .copyWith(color: colors.onSurfaceVariant)))
                    else ...[
                      if (threads.isNotEmpty) ...[
                        heading(t('Phone chats', '手机对话')),
                        for (final item
                            in threads.take(_all ? threads.length : 6))
                          KeyedSubtree(
                              key: ValueKey((item.kind, item.id, item.botId)),
                              child: row(item)),
                      ],
                      if (bots.isNotEmpty) ...[
                        heading(t('Phone assistants', '手机助手')),
                        for (final item in bots.take(_all ? bots.length : 4))
                          KeyedSubtree(
                              key: ValueKey((item.kind, item.id, item.botId)),
                              child: row(item)),
                      ],
                      if (bots.isEmpty && threads.isEmpty)
                        heading(t('No phone conversations yet', '暂无手机对话')),
                      if (threads.length > 6 || bots.length > 4)
                        TextButton(
                            onPressed: () => setState(() => _all = !_all),
                            child: Text(
                                _all
                                    ? t('Show less', '收起')
                                    : t('Show all', '显示全部'),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis)),
                    ]
                  ]));
        });
  }
}

/// A bounded entrance, rather than a perpetually ticking shimmer. The real
/// list replaces this subtree immediately; stale titles never cross-fade.
class _PhoneProjectionSkeleton extends StatelessWidget {
  const _PhoneProjectionSkeleton();
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = scheme.onSurface.withValues(alpha: .085);
    return ExcludeSemantics(
        child: TweenAnimationBuilder<double>(
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 220),
      tween: Tween(begin: .25, end: 1.0),
      curve: Easing.standard,
      builder: (_, alpha, child) => Opacity(opacity: alpha, child: child),
      child: Column(children: [
        for (final f in [.72, .54, .64])
          Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
              child: Row(children: [
                DecoratedBox(
                    decoration:
                        ShapeDecoration(shape: AppShape.xs, color: color),
                    child: const SizedBox.square(dimension: 16)),
                const SizedBox(width: 12),
                Expanded(
                    child: FractionallySizedBox(
                        widthFactor: f,
                        alignment: AlignmentDirectional.centerStart,
                        child: DecoratedBox(
                            decoration: ShapeDecoration(
                                shape: AppShape.full, color: color),
                            child: const SizedBox(height: 9)))),
              ]))
      ]),
    ));
  }
}

class MozeInlinePhonePane extends StatelessWidget {
  const MozeInlinePhonePane(
      {required this.controller, required this.fallback, super.key});
  final MozeInlinePhoneController controller;
  final Widget fallback;
  @override
  Widget build(BuildContext context) {
    final c = controller;
    return ListenableBuilder(
        listenable: c,
        child: fallback,
        builder: (context, child) {
          final room = c._selection;
          if (room == null && c._assistant == null) return child!;
          if (!c._live || (room != null && c.selectedThread == null)) {
            return _InlineNoContent(
                text: _phoneStatus(context, c._state),
                onClose: c.closeChat,
                retry: () => unawaited(c.refresh()));
          }
          if (c._assistant != null) {
            return _InlineNoContent(
                text: mozeT(
                    context,
                    'No shared chats for this assistant. Start one on the phone.',
                    '此助手暂无共享对话，请在手机发起一次会话。'),
                onClose: c.closeChat);
          }
          return _InlineChat(
              key: ValueKey((c, room!, c._visit)),
              controller: c,
              room: room,
              visit: c._visit,
              onClose: c.closeChat);
        });
  }
}

class _InlineNoContent extends StatelessWidget {
  const _InlineNoContent({required this.text, this.onClose, this.retry});
  final String text;
  final VoidCallback? onClose, retry;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Align(
      alignment: Alignment.topCenter,
      child: SingleChildScrollView(
        primary: false,
        padding: const EdgeInsets.all(14),
        child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: Material(
                color: colors.onSurface.withValues(alpha: .045),
                shape: AppShape.md,
                child: Padding(
                    padding: const EdgeInsetsDirectional.fromSTEB(14, 6, 6, 6),
                    child: LayoutBuilder(builder: (context, size) {
                      final label = Row(children: [
                        AppIcon(Icons.smartphone_outlined,
                            size: 18, color: colors.onSurfaceVariant),
                        const SizedBox(width: 10),
                        Expanded(
                            child: Semantics(
                                liveRegion: true,
                                child: Text(text,
                                    style: AppTextStyle.subheadline
                                        .of(context)
                                        .copyWith(
                                            color: colors.onSurfaceVariant)))),
                      ]);
                      final actions =
                          Wrap(alignment: WrapAlignment.end, children: [
                        if (retry != null)
                          TextButton(
                              onPressed: retry,
                              child: Text(mozeT(context, 'Refresh', '刷新'))),
                        if (onClose != null)
                          TextButton(
                              onPressed: onClose,
                              child: Text(mozeT(context, 'Close', '关闭'))),
                      ]);
                      if (size.maxWidth < 430 ||
                          MediaQuery.textScalerOf(context).scale(14) > 19) {
                        return Column(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const SizedBox(height: 6),
                              label,
                              actions
                            ]);
                      }
                      return Row(children: [Expanded(child: label), actions]);
                    })))),
      ),
    );
  }
}

/// Standalone Cocoa child/split panes require the exact grant that opened
/// them. They deliberately cannot follow a later grant or another phone.
class MozeInlinePhoneWindow extends StatefulWidget {
  const MozeInlinePhoneWindow(
      {required this.deviceId,
      required this.botId,
      required this.threadId,
      required this.grantId,
      this.onClose,
      super.key});
  final String deviceId, botId, threadId, grantId;
  final VoidCallback? onClose;
  @override
  State<MozeInlinePhoneWindow> createState() => MozeInlinePhoneWindowState();
}

class MozeInlinePhoneWindowState extends State<MozeInlinePhoneWindow> {
  late MozeInlinePhoneController _controller;
  Future<bool> flushEdits() async {
    if (!_controller._live || _controller._save == null) {
      return _controller._edits.isEmpty && _controller._macEdits.isEmpty;
    }
    return _controller.flushEdits();
  }

  @override
  void initState() {
    super.initState();
    _mount();
  }

  void _mount() {
    _controller = MozeInlinePhoneController();
    if (_id.hasMatch(widget.deviceId) &&
        _id.hasMatch(widget.botId) &&
        _id.hasMatch(widget.threadId) &&
        _ticketPattern.hasMatch(widget.grantId)) {
      _controller.addListener(_enter);
      _controller.selectDevice(widget.deviceId);
    }
  }

  @override
  void didUpdateWidget(MozeInlinePhoneWindow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.deviceId != widget.deviceId ||
        oldWidget.grantId != widget.grantId ||
        oldWidget.botId != widget.botId ||
        oldWidget.threadId != widget.threadId) {
      _controller.dispose();
      _mount();
    }
  }

  void _enter() {
    if (_controller.grantId == widget.grantId &&
        _controller.selectedThread == null) {
      _controller.openThread(
          deviceId: widget.deviceId,
          botId: widget.botId,
          threadId: widget.threadId);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = _controller;
    return ListenableBuilder(
        listenable: c,
        builder: (context, _) {
          final room = c._selection;
          if (c.grantId != widget.grantId ||
              room == null ||
              room.device != widget.deviceId ||
              room.grant != widget.grantId ||
              room.bot != widget.botId ||
              room.thread != widget.threadId ||
              c.selectedThread == null) {
            final state = c.grantId != null && c.grantId != widget.grantId
                ? _PhoneLink.expired
                : c._live || c.deviceId == null
                    ? _PhoneLink.unavailable
                    : c._state;
            return _InlineNoContent(
                text: _phoneStatus(context, state),
                retry: () => unawaited(c.refresh()),
                onClose: widget.onClose);
          }
          return _InlineChat(
              key: ValueKey((c, room, c._visit)),
              controller: c,
              room: room,
              visit: c._visit,
              onClose: widget.onClose);
        });
  }
}
