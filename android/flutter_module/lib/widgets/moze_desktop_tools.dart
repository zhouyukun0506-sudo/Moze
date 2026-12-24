import 'dart:async';
import '../core/moze_diagnostics_log.dart';
import 'dart:convert';

import 'package:cupertino_ui/cupertino_ui.dart' as cupertino;
import 'package:fl_clash/ui/shape.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    hide GlobalMaterialLocalizations, GlobalCupertinoLocalizations;
import 'package:material_ui/material_ui.dart';

import '../app_icon.dart';
import '../core/moze_bridge.dart';
import '../design_system/moze_style.dart';
import '../main.dart' show FlutterChatPage, mozeFlushDesktopEditor;
import '../moze_assets.dart';
import '../primary_core.dart';
import '../workspace_scope.dart';
import 'moze_anchored_menu.dart';
import 'm502_phonechat_content.dart' show MozePairedMessageContent;
import 'moze_theme.dart';
import 'moze_appearance.dart';
import '../moze_selectable_text.dart';
import 'paired_phone_workspace.dart'
    show
        PairedPhoneRow,
        MozeInlinePhoneWindow,
        MozeInlinePhoneWindowState,
        MozeInlinePhoneController;

part 'moze_detached_window.dart';
part 'moze_desk_controls.dart';
part 'moze_desk_snapshots.dart';
part 'moze_directory_review.dart';

const _desk = MethodChannel('app.moze.macos/productivity');
const _deadline = Duration(seconds: 6);
final _uuid = RegExp(
    r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$');

Future<Object?> _command(String action,
        [Map<String, Object?> args = const {}]) =>
    _desk.invokeMethod<Object?>('desktopCommand', {'action': action, ...args});

void _notice(BuildContext context, String en, String zh) {
  if (!context.mounted) return;
  ScaffoldMessenger.maybeOf(context)?.showSnackBar(
    SnackBar(content: Text(mozeT(context, en, zh))),
  );
}

/// No global selected device or last-open thread as a fallback. A stale tab is
/// never remapped to another account, peer, bot, PTY or access grant.
final class MozeDeskTarget {
  const MozeDeskTarget._(
      {required this.kind,
      required this.title,
      this.botId = '',
      this.groupId = '',
      this.threadId = '',
      this.deviceId = '',
      this.grantId = '',
      this.sessionId = ''});
  final String kind,
      title,
      botId,
      groupId,
      threadId,
      deviceId,
      grantId,
      sessionId;
  bool get isPhone => kind == 'phone';
  bool get isTerminal => kind == 'terminal';
  String get identity =>
      [kind, deviceId, botId, groupId, threadId, sessionId].join('|');

  static final _id = RegExp(r'^[A-Za-z0-9_.:@+-]{1,256}$');
  static bool valid(String value) => _id.firstMatch(value)?.end == value.length;
  static MozeDeskTarget? local(
      {required String? botId,
      required String? groupId,
      required String? threadId,
      required List<Map<String, Object?>> threads}) {
    final bot = botId ?? '', group = groupId ?? '', thread = threadId ?? '';
    if (!valid(thread) ||
        bot.isEmpty == group.isEmpty ||
        !valid(bot.isEmpty ? group : bot)) {
      return null;
    }
    final row = threads
        .where((r) =>
            r['threadId'] == thread &&
            (group.isNotEmpty ? r['groupId'] == group : r['botId'] == bot))
        .firstOrNull;
    final label = row?['title']?.toString().trim() ?? '';
    return MozeDeskTarget._(
        kind: 'chat',
        title: label.isEmpty ? thread : label,
        botId: bot,
        groupId: group,
        threadId: thread);
  }

  static MozeDeskTarget? phone(
      {required PairedPhoneRow? row, required String? grantId}) {
    if (row == null ||
        row.kind != 'thread' ||
        !valid(row.botId ?? '') ||
        !valid(row.id) ||
        !PrimaryCore.validPeerId(row.deviceId) ||
        !_uuid.hasMatch(grantId ?? '')) {
      return null;
    }
    return MozeDeskTarget._(
        kind: 'phone',
        title: row.title,
        botId: row.botId!,
        threadId: row.id,
        deviceId: row.deviceId,
        grantId: grantId!);
  }

  factory MozeDeskTarget.terminal(
          {required String deviceId, required String sessionId}) =>
      MozeDeskTarget._(
          kind: 'terminal',
          title: 'PTY',
          deviceId: deviceId,
          sessionId: sessionId);

  Map<String, String> toMap({String? lease}) => {
        'kind': kind,
        if (botId.isNotEmpty) 'botId': botId,
        if (groupId.isNotEmpty) 'groupId': groupId,
        if (threadId.isNotEmpty) 'threadId': threadId,
        if (deviceId.isNotEmpty) 'deviceId': deviceId,
        if (sessionId.isNotEmpty) 'sessionId': sessionId,
        if ((lease ?? grantId).isNotEmpty) 'grantId': lease ?? grantId,
      };

  static MozeDeskTarget? parse(Object? value) {
    if (value is! Map ||
        value.entries.any((e) =>
            e.key is! String ||
            e.value is! String ||
            !valid(e.value as String))) {
      return null;
    }
    final m = Map<String, String>.from(value);
    final kind = m['kind'];
    if (kind == 'chat' && m.length == 3) {
      return local(
          botId: m['botId'],
          groupId: m['groupId'],
          threadId: m['threadId'],
          threads: const []);
    }
    final grant = m['grantId'] ?? '', peer = m['deviceId'] ?? '';
    if (!_uuid.hasMatch(grant) || !PrimaryCore.validPeerId(peer)) return null;
    if (kind == 'phone' &&
        m.length == 5 &&
        m['threadId'] != null &&
        m['botId'] != null) {
      return MozeDeskTarget._(
          kind: 'phone',
          title: '',
          botId: m['botId']!,
          threadId: m['threadId']!,
          deviceId: peer,
          grantId: grant);
    }
    if (kind == 'terminal' && m.length == 4 && m['sessionId'] != null) {
      return MozeDeskTarget._(
          kind: 'terminal',
          title: 'PTY',
          sessionId: m['sessionId']!,
          deviceId: peer,
          grantId: grant);
    }
    return null;
  }
}

Future<bool> mozeOpenDetached(
    BuildContext context, MozeDeskTarget target) async {
  try {
    final grant =
        target.kind == 'chat' ? null : await MozeDeskRead.lease(target);
    if (!context.mounted) return false;
    final descriptor = target.toMap(lease: grant);
    if (MozeDeskTarget.parse(descriptor) == null) throw const FormatException();
    final ok = await _command('open', {'target': descriptor});
    if (ok == true) return true;
    if (context.mounted) {
      _notice(context, 'Close another window and try again.', '请关闭其他独立窗口后重试。');
    }
  } catch (_) {
    if (context.mounted) {
      _notice(
          context,
          target.kind == 'chat'
              ? 'Window unavailable.'
              : 'A live device grant is required.',
          target.kind == 'chat' ? '独立窗口暂不可用。' : '请在已配对手机上授权对应权限并保持连接。');
    }
  }
  return false;
}

/// Strip lives inside the existing conversation pane; the primary editor's
/// element stays mounted across breakpoints, file previews and comparison.
class MozeDesktopDeck extends StatefulWidget {
  const MozeDesktopDeck(
      {required this.active,
      required this.threads,
      required this.ready,
      required this.onSelect,
      required this.onNewChat,
      required this.child,
      this.phoneController,
      this.localWorkspace = true,
      this.phoneId,
      this.flushPhone,
      this.phoneGrantId,
      super.key});
  final MozeDeskTarget? active;
  final List<Map<String, Object?>> threads;
  final MozeInlinePhoneController? phoneController;
  final String? phoneId, phoneGrantId;
  final bool ready, localWorkspace;
  final Future<bool> Function()? flushPhone;
  final ValueChanged<MozeDeskTarget?> onSelect;
  final VoidCallback onNewChat;
  final Widget child;

  @override
  State<MozeDesktopDeck> createState() => _DeckState();
}

class _DeckState extends State<MozeDesktopDeck>
    with SingleTickerProviderStateMixin {
  late final _reveal = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 240),
    reverseDuration: const Duration(milliseconds: 190),
  );
  double? _preferredWidth;
  bool _closing = false;
  int _resizes = 0, _request = 0;
  final _running = <String, MozeDeskTarget>{};
  static int _nextTask = 0;
  int _runningEpoch = -1;

  bool get _canList =>
      mounted &&
      identical(_owner, this) &&
      widget.localWorkspace &&
      widget.ready &&
      !WorkspaceScope.switching;

  // Keep titles and identities within Flutter. The menu receives only opaque,
  // process-scoped handles, never messages, device IDs or authorization data.
  List<Map<String, Object>> _quickTasks() {
    final quick = <Map<String, Object>>[];
    final last = _runningEpoch == WorkspaceScope.epoch
        ? {for (final e in _running.entries) e.value.identity: e.key}
        : const <String, String>{};
    _running.clear();
    _runningEpoch = WorkspaceScope.epoch;
    if (!_canList) return quick;
    for (final row in widget.threads) {
      if (row['busy'] != true ||
          row['threadId'] is! String ||
          (row['botId'] != null && row['botId'] is! String) ||
          (row['groupId'] != null && row['groupId'] is! String)) {
        continue;
      }
      final group = row['groupId'] is String ? row['groupId'] as String : '';
      final local = MozeDeskTarget.local(
        botId: group.isEmpty ? row['botId'] as String? : null,
        threadId: row['threadId'] as String?,
        groupId: group,
        threads: [row],
      );
      if (local == null ||
          _running.values.any((e) => e.identity == local.identity)) {
        continue;
      }
      final handle = last[local.identity] ?? 'run-${++_nextTask}';
      _running[handle] = local;
      // Local running work only; never a phone title, query, path or output.
      quick.add({'handle': handle});
      if (quick.length >= 4) break;
    }
    return quick;
  }

  bool _stillRunning(String handle, MozeDeskTarget target) =>
      _canList &&
      _runningEpoch == WorkspaceScope.epoch &&
      _running[handle]?.identity == target.identity &&
      widget.threads.any((row) => row['busy'] == true && _owns(row, target));

  bool _owns(Map<String, Object?> row, MozeDeskTarget target) =>
      row['threadId'] == target.threadId &&
      (target.groupId.isNotEmpty
          ? row['groupId'] == target.groupId
          : row['botId'] == target.botId && (row['groupId'] ?? '') == '');

  Future<void> _loadWidth() async {
    final stamp = _resizes;
    try {
      final width = await _command('readCompareWidth');
      if (mounted &&
          stamp == _resizes &&
          width is num &&
          width.isFinite &&
          width >= 350 &&
          width <= 740) {
        setState(() => _preferredWidth = width.toDouble());
      }
    } catch (e, st) {
          /* Older hosts continue to use the adaptive width. */
          mozeLog.warn('moze_desktop_tools', 'caught exception in moze_desktop_tools.toDouble', e, st);
        }
  }

  void _resize(double? value, {bool persist = false}) {
    if (!mounted || value?.isFinite == false) return;
    _resizes++;
    if (_preferredWidth != value) setState(() => _preferredWidth = value);
    if (persist) unawaited(_saveWidth(value));
  }

  Future<void> _saveWidth(double? value) async {
    try {
      await _command('writeCompareWidth', {'width': value ?? 0.0})
          .timeout(_deadline);
    } catch (e, st) {
          /* Keep the in-memory value when the host is too old. */
          mozeLog.warn('moze_desktop_tools', 'caught exception in moze_desktop_tools.timeout', e, st);
        }
  }

  static _DeckState? _owner;
  final _tabs = <MozeDeskTarget>[];
  final _visibleRows = <String, Map<String, Object?>>{};

  // Index only open tabs, never the entire history. In particular, resizing
  // a split does not repeatedly parse ten thousand chat rows on pointer move.
  void _indexTabs() {
    _visibleRows.clear();
    final wanted = {
      for (final tab in _tabs)
        if (!tab.isPhone) (tab.botId, tab.groupId, tab.threadId): tab.identity
    };
    if (wanted.isEmpty) return;
    for (final row in widget.threads) {
      final group = row['groupId'] ?? '';
      final bot = group == '' ? row['botId'] : '';
      final thread = row['threadId'];
      if (thread is! String || group is! String || bot is! String) continue;
      final key = wanted.remove((bot, group, thread));
      if (key != null) _visibleRows[key] = row;
      if (wanted.isEmpty) break;
    }
  }

  final _external = <String>{};
  final _editor = GlobalKey();
  final _directory = GlobalKey<_DirectoryReviewState>();
  final _rail = ScrollController();
  final _keys = <String, GlobalKey>{};
  Timer? _timer;
  bool _busy = false, _showDir = false, _refreshing = false;
  bool _narrowPreview = false;
  MozeDeskTarget? _other;
  String? _opening;
  bool _available = false;
  int _order = 0;

  @override
  void initState() {
    super.initState();
    _record();
    _indexTabs();
    _owner = this;
    _desk.setMethodCallHandler(_native);
    unawaited(_windows());
    _timer = Timer.periodic(const Duration(seconds: 6), (_) {
      if (_available) {
        unawaited(_refreshStatus());
      } else {
        unawaited(_windows());
      }
    });
  }

  Future<void> _windows() async {
    final now = _order;
    try {
      final result = await _command('windows');
      if (!mounted || !identical(_owner, this) || result is! List) return;
      if (!_available) unawaited(_loadWidth());
      _available = true;
      unawaited(_refreshStatus());
      if (now == _order && result.isNotEmpty) {
        setState(() => _external.addAll(result.whereType<String>()));
      }
    } catch (e, st) {
          /* Older hosts can keep using the main editor. */
          mozeLog.warn('moze_desktop_tools', 'caught exception in moze_desktop_tools.addAll', e, st);
        }
  }

  Future<Object?> _native(MethodCall call) async {
    if (!mounted) return false;
    if (call.method == 'openRunning') {
      final token = call.arguments;
      if (token is! String) return false;
      final target = _running[token];
      if (target == null ||
          !_stillRunning(token, target) ||
          !(ModalRoute.of(context)?.isCurrent ?? true)) {
        return false;
      }
      if (target.identity == widget.active?.identity) return true;
      return await _select(target,
          validate: () =>
              _stillRunning(token, target) &&
              (ModalRoute.of(context)?.isCurrent ?? true));
    }
    if (call.method == 'newChat') {
      widget.onNewChat();
      return true;
    }
    if (call.method == 'windowClosed' && call.arguments is String) {
      _order++;
      setState(() => _external.remove(call.arguments));
      return true;
    }
    return null;
  }

  Future<void> _refreshStatus() async {
    if (!_available || _refreshing || !mounted || !identical(_owner, this)) {
      return;
    }
    final epoch = WorkspaceScope.epoch,
        peer = widget.phoneId,
        grant = widget.phoneGrantId;
    _refreshing = true;
    try {
      final primary = await PrimaryCore.load();
      if (!mounted) return;
      var state = 'unknown';
      if (primary.mode == PrimaryMode.computerFirst && primary.valid) {
        state = widget.ready ? 'localOnline' : 'localOffline';
      } else if (primary.mode == PrimaryMode.phoneFirst) {
        final id = primary.peerId ?? widget.phoneId;
        state = 'phoneUnpaired';
        if (id != null && PrimaryCore.validPeerId(id)) {
          final status = await mozeFrontendChannel
              .invokeMapMethod<String, Object?>(
                  'getPhoneRelayState', {'id': id}).timeout(_deadline);
          if (!mounted) return;
          if (status != null && status['v'] == 1 && status['deviceId'] == id) {
            state = status['connected'] != true
                ? 'phoneOffline'
                : MozeDeskRead.validGrant(status, id, 'chat')
                    ? 'phoneOnline'
                    : 'phoneLocked';
          } else {
            state = 'unknown';
          }
        }
      }
      if (!mounted ||
          !identical(_owner, this) ||
          epoch != WorkspaceScope.epoch ||
          peer != widget.phoneId ||
          grant != widget.phoneGrantId) {
        return;
      }
      final tasks = _quickTasks();
      final count = widget.threads.where((row) => row['busy'] == true).length;
      await _command('status', {
        'state': state,
        if (_canList) 'running': count,
        'tasks': tasks,
      }).timeout(_deadline);
    } catch (e, st) {
          // The native status line ages out instead of preserving a false "online".
          mozeLog.warn('moze_desktop_tools', 'caught exception in moze_desktop_tools.timeout', e, st);
        } finally {
      _refreshing = false;
    }
  }

  @override
  void didUpdateWidget(MozeDesktopDeck oldWidget) {
    super.didUpdateWidget(oldWidget);
    final target = widget.active;
    if (oldWidget.active?.identity != target?.identity ||
        oldWidget.phoneId != widget.phoneId ||
        oldWidget.phoneGrantId != widget.phoneGrantId ||
        oldWidget.active?.grantId != target?.grantId ||
        _tabs.any((t) => t.isPhone && !_matches(t))) {
      _record();
    }
    _indexTabs();
    if (!_canList || _runningEpoch != WorkspaceScope.epoch) _running.clear();
    if (oldWidget.localWorkspace != widget.localWorkspace ||
        oldWidget.ready != widget.ready ||
        oldWidget.phoneId != widget.phoneId ||
        oldWidget.phoneGrantId != widget.phoneGrantId) {
      unawaited(_refreshStatus());
    }
  }

  void _record() {
    final target = widget.active;
    if (target?.identity == _other?.identity) _other = null;
    final phone = target?.isPhone == true ? target?.deviceId : widget.phoneId;
    final grant =
        target?.isPhone == true ? target?.grantId : widget.phoneGrantId;
    bool stale(MozeDeskTarget t) =>
        t.isPhone &&
        (t.grantId != grant ||
            t.deviceId != phone ||
            (widget.phoneController != null && _phoneRow(t) == null));
    _tabs.removeWhere(stale);
    if (_other != null && stale(_other!)) _other = null;
    _keys.removeWhere((id, _) => !_tabs.any((e) => e.identity == id));
    if (!_showDir && _other == null && _reveal.value != 0) {
      _request++;
      _closing = false;
      _reveal.value = 0;
    }
    if (target == null || stale(target)) return;
    final index = _tabs.indexWhere((e) => e.identity == target.identity);
    if (index < 0) {
      if (_tabs.length >= 12) _keys.remove(_tabs.removeAt(0).identity);
      _tabs.add(target);
    } else {
      _tabs[index] = target;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final item = _keys[target.identity]?.currentContext;
      if (!mounted || item == null || !item.mounted) return;
      Scrollable.ensureVisible(item,
          alignment: .5,
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 160),
          curve: Curves.easeOutCubic);
    });
  }

  Future<bool> _flush() async {
    final active = widget.active;
    if (active == null || _external.contains(active.identity)) return true;
    try {
      final ok = active.isPhone
          ? await widget.flushPhone?.call() == true
          : await mozeFlushDesktopEditor(_editor.currentContext,
                  botId: active.botId,
                  groupId: active.groupId,
                  threadId: active.threadId)
              .timeout(_deadline);
      if (!mounted ||
          widget.active?.identity != active.identity ||
          widget.active?.grantId != active.grantId) {
        return false;
      }
      if (!ok) {
        _notice(context, 'Finish editing and save your draft first.',
            '请完成输入并确认草稿已保存。');
      }
      return ok;
    } catch (_) {
      if (mounted) {
        _notice(context, 'Could not verify the draft.', '草稿未能核验，请稍后重试。');
      }
      return false;
    }
  }

  Future<void> _detach(MozeDeskTarget target) async {
    if (_busy || widget.active?.identity != target.identity) return;
    _busy = true;
    try {
      if (!await _flush() || !mounted) return;
      _order++;
      setState(() => _opening = target.identity);
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted ||
          widget.active?.identity != target.identity ||
          target.grantId != widget.active?.grantId) {
        return;
      }
      if (await mozeOpenDetached(context, target) && mounted) {
        _external.add(target.identity);
      }
    } finally {
      _busy = false;
      if (mounted) setState(() => _opening = null);
    }
  }

  Future<bool> _select(MozeDeskTarget? target,
      {bool close = false, bool Function()? validate}) async {
    if (_busy || (validate != null && !validate())) return false;
    final prior = widget.active;
    if (!close && target?.identity == prior?.identity) return true;
    _busy = true;
    try {
      if (!await _flush() || !mounted) return false;
      if (target != null && target.isPhone) {
        if (!_matches(target)) return false;
        await MozeDeskRead.lease(target);
        if (!mounted || !_matches(target)) return false;
      }
      if (!mounted ||
          widget.active?.identity != prior?.identity ||
          widget.active?.grantId != prior?.grantId ||
          (validate != null && !validate())) {
        return false;
      }
      if (close) _remove(prior);
      widget.onSelect(target);
      return true;
    } catch (_) {
      if (mounted) {
        _notice(
            context, 'Check the selected phone authorization.', '请核对所选手机的授权。');
      }
      return false;
    } finally {
      _busy = false;
    }
  }

  void _remove(MozeDeskTarget? target) {
    if (target == null) return;
    setState(() {
      _keys.remove(target.identity);
      _visibleRows.remove(target.identity);
      _tabs.removeWhere((e) => e.identity == target.identity);
      if (_other?.identity == target.identity) {
        _request++;
        _closing = false;
        _other = null;
        _reveal.value = 0;
      }
    });
  }

  void _close(MozeDeskTarget target) {
    if (target.identity != widget.active?.identity) {
      _remove(target);
      return;
    }
    final rest = _tabs.where((e) => e.identity != target.identity);
    unawaited(_select(rest.lastOrNull, close: true));
  }

  bool _matches(MozeDeskTarget tab) =>
      _tabs
          .any((t) => t.identity == tab.identity && t.grantId == tab.grantId) &&
      (!tab.isPhone ||
          (widget.phoneGrantId == tab.grantId &&
              widget.phoneId == tab.deviceId &&
              (widget.phoneController == null || _phoneRow(tab) != null)));

  PairedPhoneRow? _phoneRow(MozeDeskTarget tab) => widget.phoneController
      ?.desktopThread(tab.deviceId, tab.grantId, tab.botId, tab.threadId);

  Future<void> _panel({MozeDeskTarget? compare, bool directory = false}) async {
    final revision = ++_request;
    if (_showDir &&
        !directory &&
        !_closing &&
        await _directory.currentState?.allowClose() == false) {
      return;
    }
    if (!mounted ||
        revision != _request ||
        (compare != null &&
            (!_matches(compare) ||
                compare.identity == widget.active?.identity))) {
      return;
    }
    final next = directory || compare != null;
    final reduced = MediaQuery.disableAnimationsOf(context);
    if (!next && !reduced && _reveal.value > 0) {
      setState(() => _closing = true);
      try {
        await _reveal.reverse().orCancel;
      } on TickerCanceled {
        return;
      }
      if (!mounted || revision != _request) return;
    }
    setState(() {
      _closing = false;
      _showDir = directory;
      _other = compare;
      _narrowPreview = next;
    });
    if (!next || reduced) {
      _reveal.value = next ? 1 : 0;
    } else {
      _reveal.forward();
    }
  }

  Future<void> _menu(BuildContext anchor, MozeDeskTarget active) async {
    final candidates = _tabs
        .where((t) => t.identity != active.identity && _matches(t))
        .toList();
    final epoch = WorkspaceScope.epoch;
    final action = await showMozeAnchoredMenu<String>(
      context: anchor,
      requestFocus: true,
      semanticLabel: mozeT(context, 'Compare side by side', '分屏对照'),
      items: [
        PopupMenuItem(
            value: 'folder',
            child: Text(mozeT(context, 'Compare local folder…', '对照本机目录…'))),
        if (_showDir || _other != null)
          PopupMenuItem(
              value: 'close',
              child: Text(mozeT(context, 'Hide comparison', '关闭对照区'))),
        if (candidates.isNotEmpty) const PopupMenuDivider(height: 9),
        for (final t in candidates)
          PopupMenuItem(
              value: t.identity,
              child: _DeskMenuLabel(
                  key: ObjectKey(t),
                  tab: t,
                  controller: widget.phoneController)),
      ],
    );
    if (!mounted ||
        !anchor.mounted ||
        epoch != WorkspaceScope.epoch ||
        widget.active?.identity != active.identity ||
        widget.active?.grantId != active.grantId ||
        !_matches(active)) {
      return;
    }
    if (action == 'folder') return _panel(directory: true);
    if (action == 'close') return _panel();
    final target = candidates.where((t) => t.identity == action).firstOrNull;
    if (target != null && _matches(target)) await _panel(compare: target);
  }

  void _cycle() {
    if (_tabs.length < 2) return;
    final index =
        _tabs.indexWhere((e) => e.identity == widget.active?.identity);
    unawaited(_select(_tabs[(index + 1) % _tabs.length]));
  }

  @override
  void dispose() {
    _timer?.cancel();
    if (identical(_owner, this)) {
      _desk.setMethodCallHandler(null);
      _owner = null;
    }
    _reveal.dispose();
    _rail.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final active = widget.active;
    final panel = _showDir || _other != null;
    final detached = active != null && _external.contains(active.identity);
    final opening = active != null && _opening == active.identity;
    final textScale = MediaQuery.textScalerOf(context).scale(14);
    final bar = textScale.clamp(18.0, 40.0).toDouble() + 34;
    return CallbackShortcuts(
      bindings: {
        if (_tabs.length > 1 && active != null)
          const SingleActivator(LogicalKeyboardKey.tab, control: true): _cycle,
      },
      child: LayoutBuilder(builder: (context, bounds) {
        final compact = bounds.maxWidth < 560;
        final narrow = bounds.maxWidth < (textScale > 22 ? 950 : 784);
        final maxWidth =
            (bounds.maxWidth - 414.0).clamp(350.0, 740.0).toDouble();
        final width = narrow
            ? bounds.maxWidth
            : (_preferredWidth ?? bounds.maxWidth * .44)
                .clamp(350.0, maxWidth)
                .toDouble();
        final content = KeyedSubtree(
            key: _editor,
            child: opening
                ? const Center(child: CircularProgressIndicator())
                : detached
                    ? Center(
                        child: TextButton.icon(
                            icon: const AppIcon(Icons.open_in_new),
                            onPressed: () => unawaited(_detach(active)),
                            label: Text(mozeT(
                                context, 'Show detached window', '切换到独立窗口'))))
                    : widget.child);
        final side = !panel
            ? null
            : IgnorePointer(
                ignoring: _closing,
                child: ExcludeFocus(
                    excluding: _closing,
                    child: _showDir
                        ? _DirectoryReview(
                            key: _directory, onClose: () => unawaited(_panel()))
                        : _Mirror(
                            key: ObjectKey(_other!),
                            target: _other!,
                            onClose: () => unawaited(_panel()))));
        return Column(children: [
          if (active != null || (panel && narrow)) ...[
            TextFieldTapRegion(
                child: SizedBox(
                    height: bar,
                    child: Row(children: [
                      Expanded(
                          child: SingleChildScrollView(
                              controller: _rail,
                              scrollDirection: Axis.horizontal,
                              padding: EdgeInsetsDirectional.only(
                                  start: compact ? 4 : 8),
                              child: Row(children: [
                                for (final tab in _tabs)
                                  if (!tab.isPhone || _matches(tab))
                                    _DeskTab(
                                        key: _keys.putIfAbsent(
                                            tab.identity, GlobalKey.new),
                                        tab: tab,
                                        phone:
                                            tab.isPhone ? _phoneRow(tab) : null,
                                        local: _visibleRows[tab.identity],
                                        active:
                                            tab.identity == active?.identity,
                                        compact: compact,
                                        onTap: () => unawaited(_select(tab)),
                                        onClose: () => _close(tab)),
                              ]))),
                      if (panel && narrow)
                        _DeckButton(
                            tooltip: mozeT(context, 'Switch pane', '切换对照区'),
                            icon: Icons.swap_horiz,
                            action: () => setState(
                                () => _narrowPreview = !_narrowPreview)),
                      if (active != null) ...[
                        _DeckButton(
                            tooltip: mozeT(
                                context, 'Open in its own window', '在独立窗口打开'),
                            icon: Icons.open_in_new,
                            action: opening
                                ? null
                                : () => unawaited(_detach(active))),
                        Builder(
                            builder: (anchor) => _DeckButton(
                                tooltip: mozeT(
                                    context, 'Compare side by side', '分屏对照'),
                                icon: Icons.vertical_split_outlined,
                                selected: panel,
                                action: () =>
                                    unawaited(_menu(anchor, active)))),
                      ],
                      SizedBox(width: compact ? 2 : 6),
                    ]))),
          ],
          Expanded(
              child: AnimatedBuilder(
            animation: _reveal,
            builder: (context, _) {
              final progress = Easing.standard.transform(_reveal.value);
              final visible =
                  panel && (!narrow || _narrowPreview) ? width * progress : 0.0;
              return Stack(fit: StackFit.expand, children: [
                Positioned.fill(
                    right: !narrow && panel ? visible + progress : 0,
                    child: Offstage(
                        offstage:
                            panel && narrow && _narrowPreview && progress == 1,
                        child: content)),
                if (side != null) ...[
                  Positioned(
                      top: 0,
                      bottom: 0,
                      right: visible - width,
                      width: width,
                      child: Offstage(
                          offstage: narrow && !_narrowPreview,
                          child: Material(
                              color: Theme.of(context).colorScheme.surface,
                              child: side))),
                  if (!narrow)
                    Positioned(
                        top: 0,
                        bottom: 0,
                        right: visible - 6.5,
                        width: 14,
                        child: IgnorePointer(
                            ignoring: _closing || progress < 1.0,
                            child: _DeskGrip(
                                width: width,
                                max: maxWidth,
                                preference: _preferredWidth,
                                onResize: _resize))),
                ]
              ]);
            },
          ))
        ]);
      }),
    );
  }
}
