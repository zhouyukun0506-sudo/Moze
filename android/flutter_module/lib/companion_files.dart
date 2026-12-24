import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'app_icon.dart';
import 'handoff_history.dart';
import 'widgets/mobile_file_line.dart';
import 'widgets/moze_handoff_history.dart';
import 'remote_file_transfer.dart';
import 'workspace_scope.dart';
import 'moze_selectable_text.dart';
import 'core/moze_diagnostics_log.dart';

String _handoffWorkspace() => WorkspaceScope.pinnedScope ?? 'local';

const _native = MethodChannel('com.openmausbot.android/frontend');
String _t(BuildContext context, String en, String zh) =>
    Localizations.localeOf(context).languageCode == 'zh' ? zh : en;

String _size(int n) => n < 1024
    ? '$n B'
    : n < 1048576
        ? '${(n / 1024).toStringAsFixed(1)} KiB'
        : '${(n / 1048576).toStringAsFixed(1)} MiB';

bool _validLeaf(Object? name) =>
    name is String &&
    name.isNotEmpty &&
    name.trim() == name &&
    !name.startsWith('.') &&
    utf8.encode(name).length <= 220 &&
    !RegExp(r'[/\\\x00-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069]')
        .hasMatch(name);

// A receipt can add a collision number, never change the base name or type.
bool _matchesName(String requested, Object? saved) {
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

class CompanionSendButton extends StatefulWidget {
  const CompanionSendButton({super.key, required this.id, required this.label});
  final String id, label;
  @override
  State<CompanionSendButton> createState() => _SendState();
}

class _SendState extends State<CompanionSendButton> {
  bool _picking = false;
  Future<void> _pick() async {
    if (_picking || widget.id.isEmpty) return;
    setState(() => _picking = true);
    try {
      // Reuse the pinned Mac upload. The native transport checks SHA-256
      // and acknowledged length; never blindly retry a missing final receipt.
      await pickDesktopFiles(context, widget.id, widget.label);
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  @override
  Widget build(BuildContext context) => Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 4,
        children: [
          TextButton.icon(
            onPressed: _picking ? null : _pick,
            icon: const AppIcon(Icons.upload_file_outlined, size: 19),
            label: Text(_t(context, 'Send files to Mac', '发送文件到 Mac')),
          ),
          MozeHandoffHistoryButton(
            deviceId: widget.id,
            deviceLabel: widget.label,
            onReupload: (pending) => pickDesktopFiles(
              context,
              pending.deviceId,
              pending.deviceLabel,
              resumePendingId: pending.id,
            ),
          ),
        ],
      );
}

/// Only explicit file attachments, never an arbitrary path parsed from prose.
class CompanionMessageFiles extends StatelessWidget {
  const CompanionMessageFiles(
      {super.key,
      required this.id,
      required this.label,
      required this.threadId,
      required this.message});
  final String id, label, threadId;
  final Map<String, Object?> message;
  @override
  Widget build(BuildContext context) {
    final files = message['attachments'], mid = message['id'];
    if (message['role'] != 'bot' ||
        files is! List ||
        mid is! String ||
        mid.isEmpty ||
        id.isEmpty ||
        threadId.isEmpty) {
      return const SizedBox.shrink();
    }
    final buttons = <Widget>[];
    for (final (i, file) in files.take(256).indexed) {
      if (file is! Map || file['kind'] != 'file' || !_validLeaf(file['name'])) {
        continue;
      }
      final path = file['path'];
      if (path is! String || path.isEmpty || path.length > 4096) continue;
      buttons.add(_ReceiveButton(
          key:
              ValueKey((id, threadId, mid, i, Object.hash(path, file['name']))),
          source: {
            'id': id,
            'threadId': threadId,
            'messageId': mid,
            'ordinal': i,
            'name': file['name'],
            'path': path
          },
          label: label));
    }
    return Column(
        crossAxisAlignment: CrossAxisAlignment.start, children: buttons);
  }
}

class _ReceiveButton extends StatefulWidget {
  const _ReceiveButton({super.key, required this.source, required this.label});
  final Map<String, Object?> source;
  final String label;
  @override
  State<_ReceiveButton> createState() => _ReceiveState();
}

Future<void> _release(String handle) async {
  try {
    await _native.invokeMethod<void>('cancelCompanionFile', {'handle': handle});
  } on PlatformException {
    // Do not claim that cancellation succeeded. Await the final receipt.
  }
}

class _ReceiveState extends State<_ReceiveButton> {
  bool _opening = false;
  String? _ticket;
  Future<void> _open() async {
    if (_opening) return;
    setState(() => _opening = true);
    try {
      final ticket = await _native.invokeMapMethod<String, Object?>(
          'prepareCompanionFile', widget.source);
      final handle = ticket?['handle'];
      if (handle is! String || handle.isEmpty) {
        throw PlatformException(code: 'file_changed');
      }
      _ticket = handle;
      if (!mounted) return;
      if (ticket?['id'] != widget.source['id'] ||
          ticket?['name'] != widget.source['name'] ||
          ticket?['folder'] != 'imports' ||
          ticket?['workspace'] is! String) {
        throw PlatformException(code: 'file_changed');
      }
      final label = widget.label;
      await showDialog<void>(
          context: context,
          barrierDismissible: false,
          builder: (_) => _ReceiveDialog(ticket: ticket!, label: label));
    } on PlatformException catch (e) {
      if (mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
            content: Text(e.code == 'file_busy'
                ? _t(context, 'Another transfer is active.', '已有文件正在传输。')
                : _t(
                    context,
                    'Refresh this Mac conversation to select the file again.',
                    '请刷新 Mac 会话，重新选择文件。'))));
      }
    } finally {
      final handle = _ticket;
      _ticket = null;
      if (handle != null) await _release(handle);
      if (mounted) setState(() => _opening = false);
    }
  }

  @override
  void dispose() {
    final handle = _ticket;
    _ticket = null;
    if (handle != null) unawaited(_release(handle));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Tooltip(
      message: _t(context, 'Save to this phone', '保存到本机'),
      child: TextButton.icon(
          onPressed: _opening ? null : _open,
          icon: const AppIcon(Icons.file_download_outlined, size: 20),
          label: Text(widget.source['name']! as String,
              maxLines: 2, overflow: TextOverflow.ellipsis)));
}

class _ReceiveDialog extends StatefulWidget {
  const _ReceiveDialog({required this.ticket, required this.label});
  final Map<String, Object?> ticket;
  final String label;
  @override
  State<_ReceiveDialog> createState() => _DialogState();
}

class _DialogState extends State<_ReceiveDialog> {
  bool _busy = false, _stopping = false, _sampling = false, _located = false;
  Map<String, Object?>? _saved;
  String? _error;
  int _bytes = 0, _total = -1, _run = 0;
  String? _transferId;
  String? _workspaceScope;
  String get handle => widget.ticket['handle']! as String;
  Map<String, Object> get args => {'handle': handle};

  Future<void> _sample(int run) async {
    if (_sampling || !mounted || !_busy || _stopping) return;
    _sampling = true;
    try {
      final value = await _native.invokeMapMethod<String, Object?>(
          'companionFileProgress', args);
      final n = value?['bytes'], total = value?['total'];
      if (mounted &&
          _busy &&
          _run == run &&
          n is int &&
          total is int &&
          total >= n &&
          n >= _bytes) {
        setState(() {
          _bytes = n;
          _total = total;
        });
      }
    } on PlatformException {
      // Progress is advisory. Only the terminal receipt is authoritative.
    } finally {
      _sampling = false;
    }
  }

  Future<void> _start() async {
    if (_busy || _stopping) return;
    final locate = _saved != null;
    final run = ++_run;
    setState(() {
      _busy = true;
      _bytes = 0;
      _total = -1;
      _error = null;
    });
    final timer = locate
        ? null
        : Timer.periodic(
            const Duration(milliseconds: 300), (_) => _sample(run));
    final ledger = MozeHandoffLedger.instance;
    Object? activeToken;
    String? transferId;
    String? scope;
    if (!locate) {
      try {
        scope = _workspaceScope ??= _handoffWorkspace();
        transferId = _transferId ??= newHandoffTransferId();
        activeToken = ledger.beginActiveTransfer();
        await ledger.trackPending(
          id: transferId,
          direction: MozeHandoffDirection.macToPhone,
          workspace: scope,
          deviceId: '${widget.ticket['id']}',
          deviceLabel: widget.label,
          requestedName: '${widget.ticket['name']}',
        );
      } catch (e, st) {
          // Tracking is advisory for receipts; never block the transfer.
          mozeLog.warn('companion_files', 'caught exception in companion_files.trackPending', e, st);
        }
    }
    try {
      final reply = locate
          ? await _native.invokeMapMethod<String, Object?>(
              'locateCompanionFile', args)
          : await _native.invokeMapMethod<String, Object?>(
              'receiveCompanionFile', args);
      if (!mounted) return;
      final size = reply?['size'], sha = reply?['sha256'];
      if (reply == null ||
          reply['handle'] != handle ||
          reply['id'] != widget.ticket['id'] ||
          reply['workspace'] != widget.ticket['workspace'] ||
          reply['folder'] != 'imports' ||
          !_matchesName(widget.ticket['name']! as String, reply['name']) ||
          sha is! String ||
          !RegExp(r'^[a-f0-9]{64}$').hasMatch(sha) ||
          size is! int ||
          size < 0 ||
          size > 500 * 1024 * 1024 ||
          reply['duplicate'] is! bool ||
          (locate &&
              (_saved?['sha256'] != sha ||
                  _saved?['name'] != reply['name'] ||
                  _saved?['size'] != size))) {
        throw PlatformException(code: 'file_invalid');
      }
      _saved = reply;
      _located = locate || _stopping;
      if (!locate) {
        try {
          await ledger.recordMacToPhoneReceipt(
            macId: '${widget.ticket['id']}',
            macLabel: widget.label,
            workspace: _workspaceScope ?? scope ?? 'local',
            requestedName: '${widget.ticket['name']}',
            savedName: reply['name'] as String,
            size: size,
            sha256: sha,
            duplicate: reply['duplicate'] as bool,
            transferId: transferId,
            pendingId: transferId,
          );
        } catch (e, st) {
          // A ledger failure never turns a real saved receipt into an error.
          mozeLog.warn('companion_files', 'caught exception in companion_files.recordMacToPhoneReceipt', e, st);
        }
      }
    } on PlatformException catch (e) {
      if (mounted) _error = e.code;
      if (transferId != null) {
        try {
          const remove = {
            'file_cancelled',
            'file_space',
            'file_invalid',
            'computer_size',
            'file_changed',
            'computer_changed',
            'file_busy',
          };
          if (remove.contains(e.code)) {
            await ledger.removePending(transferId);
          } else if (e.code == 'computer_permission' ||
              e.code == 'computer_revoked' ||
              e.code == 'computer_expired') {
            await ledger.markPendingNeedsReselect(transferId);
          }
        } catch (e, st) {
          mozeLog.warn('companion_files', 'caught exception in companion_files.markPendingNeedsReselect', e, st);
        }
      }
    } finally {
      if (activeToken != null) ledger.endActiveTransfer(activeToken);
      timer?.cancel();
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    String t(String en, String zh) => _t(context, en, zh);
    final receipt = _saved;
    final displayName = "${receipt?['name'] ?? widget.ticket['name']}";
    final stopped = _error == 'file_cancelled';
    final retryable = const {
      'file_failed',
      'computer_offline',
      'computer_failed',
      'file_space'
    }.contains(_error);
    final title = stopped
        ? t('Stopped', '已停止')
        : _error != null
            ? t('Check transfer', '传输异常')
            : receipt != null
                ? (receipt['duplicate'] == true
                    ? t('Already saved', '本机已有相同文件')
                    : t('Saved to phone', '已保存到手机'))
                : _stopping
                    ? t('Stopping…', '正在停止…')
                    : _busy
                        ? t('Receiving…', '接收中…')
                        : t('Save to phone?', '保存到手机？');
    final hint = switch (_error) {
      'computer_permission' ||
      'computer_revoked' ||
      'computer_expired' =>
        t('Mac access was denied or revoked. Refresh the conversation and select the file again.',
            'Mac 已拒绝访问或撤销授权，请刷新会话并重新选择文件。'),
      'file_space' => t('Free some space on this phone.', '手机存储空间不足。'),
      'file_invalid' || 'computer_size' => t(
          'Check the file size or checksum. Limit: 500 MiB.',
          '文件大小或校验值不符。上限 500 MiB。'),
      'computer_changed' || 'file_changed' => t(
          'The file or workspace changed. Refresh the conversation.',
          '文件或工作区已变化，请刷新会话。'),
      'computer_offline' =>
        t('Mac disconnected. Retry from the beginning.', 'Mac 已断开，重试将从头传输。'),
      'file_cancelled' || null => '',
      _ => t('Check the connection and available space.', '请检查连接和可用空间。'),
    };
    return PopScope(
        canPop: !_busy,
        child: AlertDialog(
          scrollable: true,
          title: Text(title),
          content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Padding(
                    padding: const EdgeInsetsDirectional.only(end: 10, top: 2),
                    child: MozeFileGlyph(displayName),
                  ),
                  // Keep the entire name visible before confirming the save.
                  Expanded(
                      child: Text(displayName,
                          style: Theme.of(context).textTheme.titleMedium)),
                ]),
                const SizedBox(height: 8),
                Text(
                    '${widget.label} → ${t('Phone', '手机')} · ${widget.ticket['workspace']} / imports'),
                if (_busy) ...[
                  const SizedBox(height: 12),
                  LinearProgressIndicator(
                      value: _total > 0 ? _bytes / _total : null),
                  if (_total >= 0)
                    MozeFileMetadata(
                        size: '${_size(_bytes)} / ${_size(_total)}'),
                ],
                if (hint.isNotEmpty)
                  Text(hint,
                      style: TextStyle(
                          color: Theme.of(context).colorScheme.error)),
                if (receipt != null && _error == null) ...[
                  MozeFileMetadata(size: _size(receipt['size']! as int)),
                  if (_located) ...[
                    const SizedBox(height: 8),
                    MozeSelectableText(
                        "${t('Files', '文件')} › ${receipt['workspace']} › imports › ${receipt['name']}"),
                    const SizedBox(height: 8),
                    MozeSelectableText("SHA-256 · ${receipt['sha256']}",
                        style: Theme.of(context).textTheme.bodySmall),
                  ],
                ],
              ]),
          actions: [
            if (_busy && receipt == null)
              TextButton(
                  onPressed: _stopping
                      ? null
                      : () {
                          setState(() => _stopping = true);
                          unawaited(_release(handle));
                        },
                  child: Text(t('Stop', '停止'))),
            if (!_busy)
              TextButton(
                  key: const ValueKey('receive-history'),
                  onPressed: () => unawaited(showMozeHandoffHistory(
                        context,
                        deviceId: '${widget.ticket['id']}',
                        deviceLabel: widget.label,
                      )),
                  child: Text(t('History', '交接记录'))),
            if (!_busy)
              TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: Text(receipt == null && _error == null
                      ? t('Cancel', '取消')
                      : t('Done', '完成'))),
            if (!_busy &&
                !_located &&
                !_stopping &&
                (_error == null || retryable))
              FilledButton(
                  key: const ValueKey('receive-mac-file'),
                  onPressed: _start,
                  child: Text(receipt != null
                      ? t('Locate', '定位文件')
                      : retryable
                          ? t('Retry', '重试')
                          : t('Save', '保存'))),
          ],
        ));
  }
}
