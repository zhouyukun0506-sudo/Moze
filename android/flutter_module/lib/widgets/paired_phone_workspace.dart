import 'dart:async';
import 'dart:convert';

import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart'
    show Clipboard, ClipboardData, PlatformException, LogicalKeyboardKey;
import 'package:fl_clash/ui/shape.dart';
import 'package:fl_clash/ui/surface.dart';
import 'package:fl_clash/ui/typography.dart';

import 'package:fl_clash/ui/segmented_control.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:material_ui/material_ui.dart';

import '../app_icon.dart';
import '../core/moze_bridge.dart';
import '../chat_composer_layout.dart';
import '../workspace_scope.dart';
import '../productivity_501.dart' show showMozeDocumentExport;
import 'chat_ui_components.dart' show ChatMessageActionRow;
import 'm502_phonechat_content.dart';
import 'moze_product_motion.dart' show MozeMessageArrival, MozeMotion;
import 'moze_skeleton.dart' show MozeChatSkeleton;
import 'moze_chat_composer.dart';
import 'moze_anchored_menu.dart';
import 'moze_desk_section.dart';
import 'moze_desktop_tools.dart' show MozeDeskTarget, mozeOpenDetached;
import 'moze_primitives.dart';
import 'phone_delivery_queue.dart';
import 'phone_transfer_tools.dart';
import 'moze_desktop_chat_drop.dart';
import 'moze_product_components.dart';
import 'moze_settings_layout.dart';
import '../moze_selectable_text.dart';
import '../core/moze_diagnostics_log.dart';

part 'paired_phone_inline.dart';
part 'paired_phone_inline_chat.dart';
part 'paired_phone_progress.dart';
part 'paired_phone_relay.dart';
part 'paired_phone_relay_codec.dart';

/// The shared snapshot contains only titles and status; actions need fresh consent.
/// Neither event-stream presence nor choosing a primary device grants access.
typedef PairedPhoneRow = ({
  String deviceId,
  String snapshotId,
  String kind,
  String id,
  String title,
  String? botId,
  bool busy,
  bool unread,
  int? updatedAt,
});

typedef PairedPhoneSnapshot = ({
  String deviceId,
  String snapshotId,
  List<PairedPhoneRow> rows,
  DateTime expiresAt,
});

typedef _Peer = ({String id, String name, bool connected});

enum _Unavailable {
  disabled,
  untrusted,
  upgrade,
  failed,
  removed,
  expired,
  changed
}

final _id = RegExp(r'^[A-Za-z0-9_-]{1,128}$');
final _uuid = RegExp(r'^[a-fA-F0-9]{8}(?:-[a-fA-F0-9]{4}){3}-[a-fA-F0-9]{12}$');
final _unsafe = RegExp(r'[\x00-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069]');
const _deadline = Duration(seconds: 5);

Future<List<_Peer>> _paired({bool lightweight = false}) async {
  final state = await mozeFrontendChannel
      .invokeMapMethod<String, Object?>(
          'getPhoneAccessState', lightweight ? {'pairingOnly': true} : null)
      .timeout(_deadline);
  if (state == null || state['supported'] != true) throw _Unavailable.upgrade;
  if (state['enabled'] != true) throw _Unavailable.disabled;
  if (state['tls'] != true) throw _Unavailable.untrusted;
  if (state['devicesUnreadable'] == true) throw _Unavailable.failed;
  final phones = state['pairedPhones'];
  if (phones is! List || phones.length > 20) throw _Unavailable.upgrade;
  final peers = <_Peer>[];
  final ids = <String>{};
  for (final phone in phones) {
    if (phone
        case {'id': String id, 'name': String name, 'connected': bool live}) {
      if (_id.hasMatch(id) && ids.add(id)) {
        if (phone['pending'] == true) continue;
        if (phone.containsKey('pending') && phone['pending'] != false) {
          throw _Unavailable.failed;
        }
        final clean = name.replaceAll(_unsafe, ' ').trim();
        peers.add((id: id, name: clean, connected: live));
        continue;
      }
    }
    throw _Unavailable.failed;
  }
  return peers;
}

Future<PairedPhoneSnapshot?> _snapshot(String id) async {
  // Charge the full round trip against the grant, including native queuing.
  final start = DateTime.now();
  final raw = await mozeFrontendChannel.invokeMapMethod<String, Object?>(
      'getPairedPhoneSnapshot', {'id': id}).timeout(_deadline);
  if (raw == null) return null;
  final token = raw['snapshotId'],
      ttl = raw['remainingMs'],
      items = raw['rows'];
  if (raw.keys.any((key) => !const {
            'deviceId',
            'snapshotId',
            'v',
            'remainingMs',
            'rows'
          }.contains(key)) ||
      raw['v'] is! int ||
      raw['v'] != 1 ||
      raw['deviceId'] != id ||
      token is! String ||
      !_uuid.hasMatch(token) ||
      ttl is! int ||
      ttl <= 0 ||
      ttl > 300000 ||
      items is! List ||
      items.length > 100) {
    throw _Unavailable.failed;
  }
  final expires = start.add(Duration(milliseconds: ttl));
  final now = DateTime.now();
  if (now.isBefore(start) || !expires.isAfter(now)) throw _Unavailable.expired;
  final keys = <(String, String)>{};
  final rows = <PairedPhoneRow>[];
  for (final item in items) {
    if (item is! Map ||
        item.keys.any((key) => !const {
              'kind',
              'id',
              'title',
              'botId',
              'busy',
              'unread',
              'updatedAt'
            }.contains(key))) {
      throw _Unavailable.failed;
    }
    final kind = item['kind'],
        key = item['id'],
        title = item['title'],
        bot = item['botId'],
        busy = item['busy'],
        unread = item['unread'],
        time = item['updatedAt'];
    if (kind is! String ||
        (kind != 'thread' && kind != 'bot') ||
        key is! String ||
        !_id.hasMatch(key) ||
        !keys.add((kind, key)) ||
        title is! String ||
        title.isEmpty ||
        title.length > 200 ||
        _unsafe.hasMatch(title) ||
        (bot != null && (bot is! String || !_id.hasMatch(bot))) ||
        busy is! bool ||
        unread is! bool ||
        (time != null &&
            (time is! int || time < 0 || time > 8640000000000000))) {
      throw _Unavailable.failed;
    }
    rows.add((
      deviceId: id,
      snapshotId: token,
      kind: kind,
      id: key,
      title: title.trim(),
      botId: bot as String?,
      busy: busy,
      unread: unread,
      updatedAt: time as int?
    ));
  }
  return (
    deviceId: id,
    snapshotId: token,
    rows: List<PairedPhoneRow>.unmodifiable(rows),
    expiresAt: expires
  );
}

/// Cmd+K must be scoped to the user's *explicit* choice. Never enumerate
/// previews, substitute the first paired phone, cache, or emit raw errors.
Future<PairedPhoneSnapshot?> readPairedPhoneSnapshot(String deviceId) async {
  if (!_id.hasMatch(deviceId)) return null;
  try {
    if (!(await _paired()).any((p) => p.id == deviceId)) return null;
    return await _snapshot(deviceId);
  } catch (_) {
    return null;
  }
}

class PairedPhoneWorkspace extends StatefulWidget {
  const PairedPhoneWorkspace({
    required this.onManageDevices,
    this.initialDeviceId,
    this.initialRow,
    this.initialAction,
    this.initialQuery,
    this.onIndexShared,
    this.onSelectedDevice,
    super.key,
  });

  final VoidCallback onManageDevices;
  final String? initialDeviceId;
  final PairedPhoneRow? initialRow;
  final String? initialAction;
  final String? initialQuery;
  final void Function(String deviceId, String section, List<String> titles)?
      onIndexShared;
  final ValueChanged<String>? onSelectedDevice;

  @override
  State<PairedPhoneWorkspace> createState() => _PairedPhoneWorkspaceState();
}

class _PairedPhoneWorkspaceState extends State<PairedPhoneWorkspace>
    with WidgetsBindingObserver {
  final _search = TextEditingController();
  List<_Peer> _phones = const [];
  String? _selected;
  PairedPhoneSnapshot? _preview;
  _Unavailable? _error;
  PairedPhoneRow? _focus;
  Timer? _expiry, _validation;
  int _visit = 0;
  bool _loading = true, _visible = false, _foreground = true;
  String _filter = 'all';
  String? _assistant;
  _Panel? _panel;
  PairedPhoneRow? _thread;
  int _panelEpoch = 0;
  ({int panel, String grant, String scope})? _session;
  bool _deepLink = true;
  bool _choosingFile = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _selected = widget.initialDeviceId;
    _focus = widget.initialRow;
  }

  @override
  void didUpdateWidget(PairedPhoneWorkspace oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialDeviceId == widget.initialDeviceId &&
        oldWidget.initialRow == widget.initialRow &&
        oldWidget.initialAction == widget.initialAction &&
        oldWidget.initialQuery == widget.initialQuery) {
      return;
    }
    _selected = widget.initialDeviceId;
    _focus = widget.initialRow;
    _deepLink = true;
    if (_visible && _foreground) {
      unawaited(_load());
    } else {
      _forget();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final visible = ModalRoute.isCurrentOf(context) ?? true;
    if (_visible == visible) return;
    _visible = visible;
    if (_visible && _foreground) {
      unawaited(_load());
    } else {
      _forget();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Dragging from Finder briefly makes a visible Mac window inactive.
    // A hidden window, suspended app or route change always drops this scope.
    if (state == AppLifecycleState.inactive &&
        (_panel == _Panel.files || _choosingFile) &&
        Theme.of(context).platform == TargetPlatform.macOS) {
      return;
    }
    final foreground = state == AppLifecycleState.resumed;
    if (_foreground == foreground) return;
    _foreground = foreground;
    if (foreground && _visible) {
      unawaited(_load());
    } else {
      setState(_forget);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _expiry?.cancel();
    _validation?.cancel();
    _search.dispose();
    super.dispose();
  }

  void _forget() {
    _visit++;
    _expiry?.cancel();
    _validation?.cancel();
    _preview = null;
    _error = null;
    _loading = false;
    _search.clear();
    _filter = 'all';
    _assistant = null;
    _panel = null;
    _session = null;
    _choosingFile = false;
    _thread = null;
    _panelEpoch++;
  }

  bool _current(int visit) =>
      mounted && _foreground && _visible && visit == _visit;

  void _stop(_Unavailable error) {
    final id = _selected;
    if (id != null) {
      for (final section in ['files', 'tasks']) {
        widget.onIndexShared?.call(id, section, const []);
      }
    }
    setState(() {
      _forget();
      _error = error;
    });
  }

  // While the preview is visible, check only the local control service. A
  // changed grant must not silently replace the list under a pointer or Cmd+K.
  void _validate(int visit, PairedPhoneSnapshot current) {
    _validation = Timer(const Duration(seconds: 5), () async {
      if (!_current(visit)) return;
      try {
        final next = await _snapshot(current.deviceId);
        if (!_current(visit)) return;
        if (next == null) return _stop(_Unavailable.expired);
        if (next.snapshotId != current.snapshotId ||
            !listEquals(next.rows, current.rows)) {
          final lease = _session;
          if (lease == null ||
              lease.panel != _panelEpoch ||
              _panel == null ||
              _focus != null) {
            return _stop(_Unavailable.changed);
          }
          // The background phone publisher rotates snapshot IDs frequently.
          // An opened panel may survive a refresh only with the same live
          // grant, same scope and same conversation, never by title alone.
          final fresh = await MozeInlinePhoneController._leaseFor(
              current.deviceId,
              scope: lease.scope);
          if (!_current(visit)) return;
          if (_panelEpoch != lease.panel ||
              _session != lease ||
              fresh.grant != lease.grant) {
            return _stop(_Unavailable.changed);
          }
          final old = _thread;
          final live = old == null
              ? null
              : next.rows
                  .where((row) =>
                      row.kind == old.kind &&
                      row.botId == old.botId &&
                      row.id == old.id &&
                      row.deviceId == old.deviceId)
                  .firstOrNull;
          if (old != null && live == null) return _stop(_Unavailable.changed);
          final left = next.expiresAt.difference(DateTime.now());
          if (left <= Duration.zero) return _stop(_Unavailable.expired);
          _expiry?.cancel();
          _expiry = Timer(left, () {
            if (_current(visit)) _stop(_Unavailable.expired);
          });
          setState(() {
            _thread = live;
            _preview = next;
          });
          _validate(visit, next);
          return;
        }
        _validate(visit, current);
      } catch (_) {
        if (_current(visit)) _stop(_Unavailable.failed);
      }
    });
  }

  Future<void> _load({bool remember = false}) async {
    setState(() {
      _forget();
      _loading = true;
    });
    final visit = _visit;
    final id = _selected;
    try {
      final phones = await _paired();
      if (!_current(visit)) return;
      _phones = phones;
      if (id == null) {
        setState(() => _loading = false);
        return;
      }
      if (!phones.any((p) => p.id == id)) throw _Unavailable.removed;
      final target = _focus;
      if (target != null && target.deviceId != id) throw _Unavailable.changed;
      final next = await _snapshot(id);
      if (!_current(visit)) return;
      if (next != null) {
        if (target != null && !next.rows.contains(target)) {
          throw _Unavailable.changed;
        }
        final left = next.expiresAt.difference(DateTime.now());
        if (left <= Duration.zero) throw _Unavailable.expired;
        _expiry = Timer(left, () {
          if (_current(visit)) _stop(_Unavailable.expired);
        });
        _validate(visit, next);
      } else if (target != null) {
        throw _Unavailable.expired;
      }
      setState(() {
        _preview = next;
        _loading = false;
        if (_deepLink && target == null) {
          _panel = _Panel.values
              .where((p) => p != _Panel.chat && p.name == widget.initialAction)
              .firstOrNull;
        }
        _deepLink = false;
      });
      if (remember) widget.onSelectedDevice?.call(id);
    } catch (error) {
      if (!_current(visit)) return;
      if (error != _Unavailable.changed &&
          error != _Unavailable.expired &&
          error != _Unavailable.removed) {
        _phones = const [];
      }
      _stop(error is _Unavailable ? error : _Unavailable.failed);
    }
  }

  void _select(String? id) {
    _selected = id;
    _deepLink = false;
    _focus = null;
    unawaited(_load(remember: id != null));
  }

  @override
  Widget build(BuildContext context) {
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    final wide = MediaQuery.sizeOf(context).width >= 740 * scale.clamp(1, 1.7);
    final detailOnly = !wide && _selected != null && _phones.isNotEmpty;
    return Scaffold(
      appBar: settingsPageBar(
        context,
        title: mozeT(context, 'Phone workspace', '手机工作区'),
        leading: detailOnly ? BackButton(onPressed: () => _select(null)) : null,
        actions: [
          IconButton(
            key: const ValueKey('paired-phone-refresh'),
            tooltip: mozeT(context, 'Check sharing', '检查共享状态'),
            onPressed: _loading ? null : () => _select(_selected),
            icon: const AppIcon(Icons.refresh),
          ),
          IconButton(
            key: const ValueKey('paired-phone-manage'),
            tooltip: mozeT(context, 'Devices & pairing', '设备与配对'),
            onPressed: widget.onManageDevices,
            icon: const AppIcon(Icons.devices_outlined),
          ),
        ],
      ),
      body: !_foreground || !_visible
          ? const SizedBox.shrink()
          : SafeArea(
              top: false,
              child: Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 1120),
                  child: _phones.isEmpty
                      ? SettingsPaneList(children: [_message(context)])
                      : Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                              if (!detailOnly)
                                Expanded(
                                    flex: wide ? 1 : 2,
                                    child: _roster(context)),
                              if (wide) const VerticalDivider(width: 1),
                              if (wide || detailOnly)
                                Expanded(flex: 2, child: _details(context)),
                            ]),
                ),
              ),
            ),
    );
  }

  Widget _roster(BuildContext context) {
    return ListView(
      primary: false,
      padding: const EdgeInsets.all(MozeStyle.gutter),
      children: [
        MozeSectionHeader(mozeT(context, 'Paired phones', '已配对手机')),
        for (final p in _phones)
          SettingsGroup(
            first: p == _phones.first,
            last: p == _phones.last,
            child: MozeSettingRow(
              key: ValueKey(('phone-peer', p.id)),
              title: p.name.isEmpty ? mozeT(context, 'Phone', '手机') : p.name,
              subtitle: [
                if (p.connected)
                  mozeT(context, 'Connected to Mac', '已连接到 Mac')
                else
                  mozeT(context, 'Paired', '已配对'),
                if (_phones.where((other) => other.name == p.name).length > 1)
                  p.id.substring(p.id.length > 6 ? p.id.length - 6 : 0),
              ].join(' · '),
              icon: Icons.smartphone_outlined,
              selected: p.id == _selected,
              onTap: () => _select(p.id),
            ),
          ),
        if (_error != null && _selected == null) _message(context),
      ],
    );
  }

  Widget _message(BuildContext context) {
    String t(String en, String zh) => mozeT(context, en, zh);
    if (_loading) {
      return LinearProgressIndicator(
          semanticsLabel: t('Checking sharing', '正在检查共享状态'));
    }
    final (en, zh) = switch (_error) {
      _Unavailable.disabled => ('Phone access is off', '手机连接已关闭'),
      _Unavailable.untrusted => ('A secure connection is required', '需要安全连接'),
      _Unavailable.upgrade => (
          'Update Moze to view phone sharing',
          '请更新 Moze 以查看手机共享'
        ),
      _Unavailable.failed => ('Unable to verify sharing', '无法核验共享状态'),
      _Unavailable.removed => ('This phone is no longer paired', '此手机已解除配对'),
      _Unavailable.expired => ('Preview expired or withdrawn', '预览已过期或撤回'),
      _Unavailable.changed => ('The shared list has changed', '共享列表有更新'),
      null when _phones.isEmpty => ('No paired phones', '尚未配对手机'),
      null when _selected == null => (
          'Choose a phone to see what it shared',
          '选择手机查看共享内容'
        ),
      null => ('No active preview', '暂无共享预览'),
    };
    final manage =
        _error == _Unavailable.disabled || (_phones.isEmpty && _error == null);
    final retry =
        _error == _Unavailable.changed || _error == _Unavailable.failed;
    return MozeFeedback(
      title: t(en, zh),
      icon: manage ? Icons.phonelink : Icons.info_outline,
      message: _error == _Unavailable.expired ||
              (_error == null && _selected != null && _phones.isNotEmpty)
          ? t('Share the list on your phone, then refresh here.',
              '在手机上共享列表，再到这里刷新。')
          : null,
      actionLabel: manage
          ? t('Devices & pairing', '设备与配对')
          : retry
              ? t('Refresh', '刷新')
              : null,
      onAction: manage
          ? widget.onManageDevices
          : retry
              ? () => _select(_selected)
              : null,
    );
  }

  Widget _details(BuildContext context) {
    final phone = _phones.where((p) => p.id == _selected).firstOrNull;
    final preview = _preview;
    final focus = _focus;
    final panel = _panel;
    final epoch = _panelEpoch;
    final visit = _visit;
    if (phone != null && panel != null) {
      return _RelayPanel(
        key: ValueKey((phone.id, epoch)),
        peer: phone,
        panel: panel,
        thread: _thread,
        initialQuery: widget.initialDeviceId == phone.id &&
                widget.initialAction == panel.name
            ? widget.initialQuery
            : null,
        active: () =>
            _current(visit) &&
            epoch == _panelEpoch &&
            _selected == phone.id &&
            (panel != _Panel.chat ||
                preview?.expiresAt.isAfter(DateTime.now()) == true),
        onClose: () => setState(() {
          _panelEpoch++;
          _panel = null;
          _thread = null;
        }),
        onDelegated: (grant, scope) {
          if (_current(visit) && _panelEpoch == epoch) {
            _session = (panel: epoch, grant: grant, scope: scope);
          }
        },
        onIndexShared: widget.onIndexShared,
        onRevoked: _stop,
        onPicker: (isOpen) {
          if (mounted && _panelEpoch == epoch) _choosingFile = isOpen;
        },
      );
    }
    final query = _search.text.trim().toLowerCase();
    String t(String en, String zh) => mozeT(context, en, zh);
    final filtered = preview?.rows
            .where((item) =>
                (focus == null || item == focus) &&
                (_assistant == null ||
                    (item.kind == 'thread' && item.botId == _assistant)) &&
                (_filter == 'all' || _filter == item.kind) &&
                item.title.toLowerCase().contains(query))
            .toList(growable: false) ??
        [];
    return ListView(
        primary: false,
        padding: const EdgeInsets.all(MozeStyle.gutter),
        key: ValueKey(('phone-preview', _selected)),
        children: [
          if (phone != null)
            MozeSectionHeader(
                phone.name.isEmpty ? t('Phone', '手机') : phone.name),
          if (phone != null && !_loading && _error == null)
            MozeActionRow(children: [
              for (final action in _Panel.values.where((p) => p != _Panel.chat))
                IconButton(
                  key: ValueKey('relay-open-${action.name}'),
                  tooltip: action.label(context),
                  icon: AppIcon(action.icon),
                  onPressed: () => setState(() {
                    _panelEpoch++;
                    _panel = action;
                  }),
                ),
            ]),
          if (preview == null)
            _message(context)
          else ...[
            MozeStatusLabel(
              t('Shared preview · Read only', '共享预览 · 只读'),
              icon: Icons.lock_outline,
              detail: t('Status at time of sharing', '状态截至共享时'),
            ),
            const SizedBox(height: MozeStyle.inset),
            if (focus != null || _assistant != null)
              MozeActionRow(children: [
                TextButton(
                  onPressed: () => setState(() {
                    _focus = null;
                    _assistant = null;
                  }),
                  child: Text(t('Show all', '显示全部')),
                )
              ])
            else if (preview.rows.isNotEmpty) ...[
              MozeSearchField(
                controller: _search,
                hint: t('Search shared titles', '搜索共享标题'),
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: MozeStyle.gap),
              SegmentedControl<String>(
                segments: [
                  ('all', t('All', '全部')),
                  ('thread', t('Chats', '会话')),
                  ('bot', t('Assistants', '助手')),
                ],
                value: _filter,
                onChanged: (choice) => setState(() => _filter = choice),
              ),
              const SizedBox(height: MozeStyle.inset),
            ],
            if (filtered.isEmpty)
              MozeFeedback(
                  title: preview.rows.isEmpty
                      ? t('The shared list is empty', '共享列表为空')
                      : _assistant != null
                          ? t('No shared chats for this assistant', '该助手暂无共享会话')
                          : t('No matching titles', '未找到匹配标题')),
            for (int index = 0; index < filtered.length; index++)
              _entry(context, filtered[index], index, filtered.length),
          ],
        ]);
  }

  Widget _entry(
      BuildContext context, PairedPhoneRow item, int index, int length) {
    final local = MaterialLocalizations.of(context);
    final time = item.updatedAt;
    final date = time == null || time <= 0
        ? null
        : DateTime.fromMillisecondsSinceEpoch(time);
    final thread = item.kind == 'thread';
    final kind = thread
        ? mozeT(context, 'Chat', '会话')
        : mozeT(context, 'Assistant', '助手');
    return SettingsGroup(
      first: index == 0,
      last: index == length - 1,
      child: Column(children: [
        if (index > 0)
          MozeStyle.divider(context, indent: MozeStyle.rowTextStart),
        MozeSettingRow(
          key: ValueKey(('phone-row', item.snapshotId, item.kind, item.id)),
          title: item.title.isEmpty
              ? mozeT(context, 'Untitled', '未命名')
              : item.title,
          icon: thread ? Icons.chat_bubble_outline : Icons.person_outline,
          onTap: thread && item.botId == null
              ? null
              : () {
                  if (_preview?.rows.contains(item) != true ||
                      _preview?.expiresAt.isAfter(DateTime.now()) != true) {
                    return;
                  }
                  setState(() {
                    if (!thread) {
                      _focus = null;
                      _assistant = item.id;
                      _search.clear();
                      _filter = 'all';
                    } else {
                      _panelEpoch++;
                      _thread = item;
                      _panel = _Panel.chat;
                    }
                  });
                },
          subtitle: [
            kind,
            if (item.busy) mozeT(context, 'Running', '执行中'),
            if (item.unread) mozeT(context, 'Unread', '未读'),
            if (date != null) local.formatShortDate(date),
          ].join(' · '),
        ),
      ]),
    );
  }
}
