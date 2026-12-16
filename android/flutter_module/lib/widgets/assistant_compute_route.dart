// This is a selector for the existing Android shared-computer grant. It
// neither routes messages nor issues terminal commands. The grant is shared
// by phone assistants, not restricted to a single bot or to compilation.
import 'dart:async';

import 'package:fl_clash/ui/typography.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:material_ui/material_ui.dart';

import '../app_icon.dart';
import '../core/moze_bridge.dart';
import '../primary_core.dart';
import '../workspace_scope.dart';
import 'moze_product_components.dart';
import 'moze_product_motion.dart';

class AssistantComputeRoutePage extends StatefulWidget {
  const AssistantComputeRoutePage({required this.onManageDevices, super.key});
  final VoidCallback onManageDevices;

  @override
  State<AssistantComputeRoutePage> createState() => _ComputeRouteState();
}

typedef _Mac = ({
  String id,
  String name,
  int pairedAt,
  bool selected,
  bool available,
});

class _ComputeRouteState extends State<AssistantComputeRoutePage>
    with WidgetsBindingObserver {
  List<_Mac>? _rows;
  WorkspaceTicket? _workspace;
  bool _busy = false;
  bool _promptOpen = false;
  bool _inactive = false;
  int _request = 0;
  String? _notice;

  String _t(String en, String zh) => mozeT(context, en, zh);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_refresh());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _request++;
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _inactive = state != AppLifecycleState.resumed;
    if (_inactive) {
      _request++;
      _workspace = null;
    } else {
      unawaited(_refresh());
    }
  }

  bool _current(int request) => mounted && !_inactive && request == _request;

  Future<List<_Mac>> _read(WorkspaceTicket ticket) async {
    if (!ticket.isLocal || ticket.nativeEpoch == null || !ticket.isCurrent) {
      throw StateError('Local phone workspace required');
    }
    final result = await mozeFrontendChannel
        .invokeListMethod<Object?>('getComputerConnections')
        .timeout(const Duration(seconds: 20));
    if (result == null || !await ticket.verify()) {
      throw StateError('Workspace changed');
    }
    final ids = <String>{};
    final peers = <_Mac>[];
    for (final item in result) {
      if (item is! Map) throw const FormatException();
      final id = item['id'];
      final pairedAt = item['pairedAt'];
      final label = item['label'];
      if (id is! String ||
          !PrimaryCore.validPeerId(id) ||
          !ids.add(id) ||
          item['assistantEnabled'] is! bool ||
          pairedAt is! int ||
          pairedAt < 0) {
        throw const FormatException();
      }
      final name = (label is String ? label : '')
          .replaceAll(
              RegExp(
                  r'[\x00-\x1f\x7f-\x9f\u061c\u200e\u200f\u2028-\u202e\u2066-\u2069]'),
              ' ')
          .trim();
      peers.add((
        id: id,
        name: name.isEmpty ? 'Mac' : String.fromCharCodes(name.runes.take(80)),
        pairedAt: pairedAt,
        selected: item['assistantEnabled'] == true,
        available: item['state'] == 'connected' &&
            item['online'] == true &&
            item['tls'] == true &&
            item['revoked'] != true &&
            item['paired'] != false &&
            pairedAt > 0,
      ));
    }
    if (peers.where((m) => m.selected).length > 1) {
      throw const FormatException();
    }
    return peers;
  }

  Future<void> _refresh() async {
    if (_inactive) return;
    final request = ++_request;
    setState(() {
      _busy = true;
      _notice = null;
      _promptOpen = false;
      _rows = null;
    });
    try {
      if (defaultTargetPlatform != TargetPlatform.android) {
        throw StateError('Phone only');
      }
      final scope = await WorkspaceScope.capture();
      if (!_current(request)) return;
      if (scope == null || !scope.isLocal) {
        _notice =
            _t('Open this setting in the phone workspace.', '请在手机本机工作区设置。');
        return;
      }
      final peers = await _read(scope);
      if (!_current(request)) return;
      _workspace = scope;
      _rows = peers;
    } catch (_) {
      if (_current(request)) {
        _notice = _t('Could not verify the paired Macs.', '无法核实已配对的 Mac。');
      }
    } finally {
      if (_current(request)) setState(() => _busy = false);
    }
  }

  String _identity(_Mac row, {bool compact = false}) {
    if (!compact) return '${row.name} · ${row.id}';
    final name = row.name.runes.length > 24
        ? '${String.fromCharCodes(row.name.runes.take(24))}…'
        : row.name;
    final n = row.id.length;
    return '$name · ${row.id.substring(n > 8 ? n - 8 : 0)}';
  }

  Future<void> _change(_Mac? next) async {
    final scope = _workspace;
    final peers = _rows;
    if (_busy ||
        _inactive ||
        scope == null ||
        peers == null ||
        !scope.isCurrent) {
      return;
    }
    final previous = peers.where((m) => m.selected).firstOrNull;
    if (next?.id == previous?.id || (next != null && !next.available)) return;
    final request = ++_request;
    setState(() {
      _busy = true;
      _notice = null;
      _promptOpen = true;
    });
    try {
      final allow = await showDialog<bool>(
        context: context,
        animationStyle: MozeMotion.style(context),
        builder: (ctx) => AlertDialog(
          scrollable: true,
          title: Text(next == null
              ? _t('Remove access?', '关闭助手访问？')
              : _t('Allow Mac tools?', '允许助手使用 Mac？')),
          content: Text([
            if (next != null) _identity(next),
            if (previous != null)
              _t('Remove access to ${_identity(previous)}.',
                  '取消对 ${_identity(previous)} 的授权。'),
            if (next != null)
              _t('Phone assistants may run commands and control this Mac’s screen until you turn access off. This applies to all eligible chats.',
                  '手机助手可以执行命令和控制这台 Mac 的屏幕，直到你关闭授权。此权限适用于所有符合条件的手机会话。'),
          ].join('\n\n')),
          actions: [
            TextButton(
                key: const ValueKey('compute-cancel'),
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(_t('Cancel', '取消'))),
            FilledButton(
                key: const ValueKey('compute-confirm'),
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(
                    next == null ? _t('Remove', '关闭') : _t('Allow', '授权'))),
          ],
        ),
      );
      if (allow != true || !_current(request)) return;
      setState(() => _promptOpen = false);
      final fresh = await _read(scope);
      if (!mounted ||
          !_current(request) ||
          ModalRoute.of(context)?.isCurrent != true) {
        return;
      }
      final old = fresh.where((m) => m.selected).firstOrNull;
      if (old?.id != previous?.id ||
          old?.pairedAt != previous?.pairedAt ||
          (next != null && !fresh.contains(next))) {
        _rows = fresh;
        _notice = _t('Device or access changed. Check your selection.',
            '设备或授权已变化，请重新选择。');
        return;
      }
      await mozeFrontendChannel.invokeMethod<void>('setAssistantMac', {
        'id': next?.id,
        'guarded': true,
        'expectedMacId': previous?.id,
        'workspaceEpoch': scope.nativeEpoch,
      }).timeout(const Duration(seconds: 12));
      if (!_current(request)) return;
      final checked = await _read(scope);
      if (!_current(request)) return;
      _rows = checked;
      final actual = checked.where((m) => m.selected).firstOrNull;
      if (actual?.id != next?.id || actual?.pairedAt != next?.pairedAt) {
        _notice = _t('Access change could not be verified.', '授权变更未能核实。');
      }
    } catch (_) {
      if (_current(request)) {
        _rows = null;
        _notice = _t('Access status unknown. Refresh before trying again.',
            '授权状态待核实，请刷新后查看。');
      }
    } finally {
      if (_current(request)) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final rows = _rows;
    final selected = rows?.where((m) => m.selected).firstOrNull;
    return Scaffold(
      appBar: AppBar(
        title: Text(_t('Mac tools', '借用 Mac 算力'),
            maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          IconButton(
              onPressed: _busy ? null : _refresh,
              tooltip: _t('Refresh', '刷新'),
              icon: const AppIcon(Icons.refresh)),
        ],
      ),
      body: SafeArea(
          child: ListView(
        padding: const EdgeInsets.symmetric(
            horizontal: MozeStyle.gutter, vertical: MozeStyle.gap),
        children: [
          Text(
              _t('Chats stay on your phone. Phone assistants can use tools on one Mac at a time.',
                  '会话保留在手机上。手机助手一次只能借用一台 Mac。'),
              style: AppTextStyle.subheadline.of(context)),
          if (_busy && !_promptOpen)
            const Padding(
                padding: EdgeInsets.only(top: 12),
                child: LinearProgressIndicator()),
          if (_notice != null) MozeFeedback(title: _notice!, error: true),
          if (rows != null) ...[
            MozeSectionHeader(_t('Assistant access', '助手访问')),
            MozeSettingRow(
                key: const ValueKey('compute-off'),
                icon: Icons.smartphone_outlined,
                title: _t('Phone only', '仅使用手机'),
                selected: selected == null,
                showChevron: false,
                onTap: _busy || selected == null ? null : () => _change(null)),
            for (final row in rows)
              MozeSettingRow(
                  key: ValueKey('compute-peer-${row.id}'),
                  icon: Icons.laptop_mac,
                  title: _identity(row, compact: true),
                  subtitle: row.available
                      ? row.selected
                          ? _t('Access allowed', '已授权')
                          : _t('Available', '可授权')
                      : row.selected
                          ? _t('Unavailable · access still on', '暂不可用 · 授权仍有效')
                          : _t('Reconnect or pair again', '请重连或重新配对'),
                  selected: row.selected,
                  enabled: row.available || row.selected,
                  showChevron: false,
                  onTap: _busy || row.selected || !row.available
                      ? null
                      : () => _change(row)),
            MozeStyle.divider(context),
            MozeSettingRow(
                title: _t('Devices & pairing', '设备与配对'),
                key: const ValueKey('compute-devices'),
                icon: Icons.devices_outlined,
                onTap: _busy ? null : widget.onManageDevices),
          ],
        ],
      )),
    );
  }
}
