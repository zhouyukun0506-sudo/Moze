import 'dart:async';

import 'package:fl_clash/ui/shape.dart';
import 'package:fl_clash/ui/surface.dart';
import 'package:fl_clash/ui/typography.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../app_icon.dart';
import '../core/moze_bridge.dart';
import '../handoff_history.dart';
import 'moze_delivery_status.dart';
import 'moze_product_components.dart';

/// 507 item 30: read-only workspace recheck.
///
/// Rechecks three independent facts for the current workspace:
/// 1. message receipts (server send-status/answer-recovery reads),
/// 2. answer final state (answer-recovery GET),
/// 3. pending file handoff landing results (verifyHandoffTransfer).
///
/// It never sends, continues, retries, re-uploads, saves state or marks
/// anything read. Deliberately limited to the three read-only channel methods
/// below; tests assert no other host method is invoked.
enum MozeVerifyGroup { receipts, answers, files }

enum MozeVerifyItemState {
  running,
  ok,
  warning,
  failed,
  unsupported,
  cancelled
}

class MozeVerifyItem {
  const MozeVerifyItem({
    required this.id,
    required this.group,
    required this.title,
    required this.detail,
    required this.state,
  });

  final String id;
  final MozeVerifyGroup group;
  final String title;
  final String detail;
  final MozeVerifyItemState state;

  MozeVerifyItem copyWith({String? detail, MozeVerifyItemState? state}) =>
      MozeVerifyItem(
        id: id,
        group: group,
        title: title,
        detail: detail ?? this.detail,
        state: state ?? this.state,
      );

  bool get running => state == MozeVerifyItemState.running;
}

class _RecoveryRead {
  const _RecoveryRead(this.kind, this.state, this.reason, this.runId);
  final String kind; // ok | unsupported | failed
  final String state;
  final String reason;
  final String? runId;
}

/// Controller for [MozeWorkspaceVerifySheet]. All work is fenced by per-item
/// tokens, so a cancelled or superseded read can never overwrite newer state.
class MozeWorkspaceVerifyController extends ChangeNotifier {
  MozeWorkspaceVerifyController({
    required this.workspace,
    MethodChannel? channel,
    this.zh = false,
    this.timeout = const Duration(seconds: 8),
    Future<List<MozeDeliveryEntry>> Function()? deliveries,
    Future<List<MozePendingHandoff>> Function()? files,
  })  : _channel = channel ?? mozeFrontendChannel,
        _deliveries = deliveries,
        _files = files;

  final String workspace;
  final MethodChannel _channel;
  final bool zh;
  final Duration timeout;
  final Future<List<MozeDeliveryEntry>> Function()? _deliveries;
  final Future<List<MozePendingHandoff>> Function()? _files;

  bool _disposed = false;
  bool _running = false;
  bool _cancelled = false;
  bool _hasRun = false;
  int _runGeneration = 0;
  int _tokenSeq = 0;
  final Map<String, int> _tokens = {};
  final Map<String, MozeVerifyItem> _items = {};
  final Map<MozeVerifyGroup, bool> _groupRunning = {
    for (final group in MozeVerifyGroup.values) group: false,
  };
  final Map<MozeVerifyGroup, String?> _groupErrors = {};
  final Map<MozeVerifyGroup, String?> _groupNotes = {};
  final Map<String, MozeDeliveryEntry> _deliverySources = {};
  final Map<String, MozePendingHandoff> _fileSources = {};

  bool get running => _running;
  bool get cancelled => _cancelled;
  bool get hasRun => _hasRun;
  bool get finished => _hasRun && !_running;

  List<MozeVerifyItem> get items => List.unmodifiable(_items.values);
  List<MozeVerifyItem> itemsFor(MozeVerifyGroup group) =>
      List.unmodifiable(_items.values.where((item) => item.group == group));
  bool groupRunning(MozeVerifyGroup group) => _groupRunning[group] == true;
  String? groupError(MozeVerifyGroup group) => _groupErrors[group];
  String? groupNote(MozeVerifyGroup group) => _groupNotes[group];

  /// Items that now reached a confirmed answer/message/file result.
  int get resolvedCount =>
      items.where((item) => item.state == MozeVerifyItemState.ok).length;

  /// Items the person still needs to look at locally. Nothing is changed by
  /// opening or rechecking them.
  int get manualCount => items
      .where((item) => const {
            MozeVerifyItemState.warning,
            MozeVerifyItemState.failed,
            MozeVerifyItemState.unsupported,
            MozeVerifyItemState.cancelled,
          }.contains(item.state))
      .length;

  /// Sources that could not be read or whose host does not support the check.
  /// These remain explicitly unverified even when another source succeeded.
  List<MozeVerifyGroup> get sourcesNotUpdated => [
        for (final group in MozeVerifyGroup.values)
          if (_groupErrors[group] != null ||
              itemsFor(group).any((item) =>
                  item.state == MozeVerifyItemState.unsupported))
            group,
      ];

  /// Exact local destination for one checked item, used only for navigation.
  MozeDeliveryEntry? deliveryForItem(String id) => _deliverySources[id];
  MozePendingHandoff? pendingForItem(String id) => _fileSources[id];

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _cancelInternal();
    super.dispose();
  }

  void _cancelInternal() {
    _runGeneration++;
    _cancelled = true;
    _running = false;
    _tokens.clear();
    for (final key in _items.keys.toList()) {
      final item = _items[key]!;
      if (item.running) {
        _items[key] = item.copyWith(
          state: MozeVerifyItemState.cancelled,
          detail: zh ? '已取消，未完成核对。' : 'Cancelled before this check finished.',
        );
      }
    }
    for (final group in MozeVerifyGroup.values) {
      _groupRunning[group] = false;
    }
  }

  /// Cancels every in-flight read. Late host replies are ignored.
  void cancel() {
    if (!_running && !_items.values.any((item) => item.running)) return;
    _cancelInternal();
    _notify();
  }

  String _t(String en, String zhText) => zh ? zhText : en;

  /// Starts (or restarts) all three independent read-only checks.
  Future<void> verifyAll() async {
    final generation = ++_runGeneration;
    _cancelled = false;
    _running = true;
    _hasRun = true;
    _tokens.clear();
    _items.clear();
    _deliverySources.clear();
    _fileSources.clear();
    for (final group in MozeVerifyGroup.values) {
      _groupRunning[group] = true;
      _groupErrors[group] = null;
      _groupNotes[group] = null;
    }
    _notify();
    await Future.wait([
      _runGroup(MozeVerifyGroup.receipts, generation),
      _runGroup(MozeVerifyGroup.answers, generation),
      _runGroup(MozeVerifyGroup.files, generation),
    ]);
    if (_disposed || generation != _runGeneration || _cancelled) return;
    _running = false;
    for (final group in MozeVerifyGroup.values) {
      _groupRunning[group] = false;
    }
    _notify();
  }

  bool _live(int generation) =>
      !_disposed && !_cancelled && generation == _runGeneration;

  Future<void> _runGroup(MozeVerifyGroup group, int generation) async {
    try {
      if (group == MozeVerifyGroup.files) {
        await _runFiles(generation);
      } else {
        await _runMessages(group, generation);
      }
    } catch (_) {
      if (_live(generation)) {
        _groupErrors[group] =
            _t('Could not check this source right now.', '暂时无法核对这一来源。');
      }
    } finally {
      if (_live(generation)) {
        _groupRunning[group] = false;
        _notify();
      }
    }
  }

  Future<List<MozeDeliveryEntry>> _loadDeliveries() async {
    final loader = _deliveries;
    if (loader == null) return const [];
    final rows = await loader();
    return rows
        .where((row) => row.workspace == workspace && row.isPending)
        .toList();
  }

  Future<void> _runMessages(MozeVerifyGroup group, int generation) async {
    List<MozeDeliveryEntry> entries;
    try {
      entries = await _loadDeliveries();
    } catch (_) {
      if (_live(generation)) {
        _groupErrors[group] =
            _t('Could not read pending messages.', '无法读取待核对的待处理消息。');
        _groupNotes[group] = null;
      }
      return;
    }
    if (!_live(generation)) return;
    if (entries.isEmpty) {
      _groupNotes[group] =
          _t('No pending messages in this workspace.', '当前工作区没有待处理的消息。');
      _notify();
      return;
    }
    for (final entry in entries) {
      if (!_live(generation)) return;
      final id = group == MozeVerifyGroup.receipts
          ? 'receipt:${entry.sendId}'
          : 'answer:${entry.sendId}';
      final title = group == MozeVerifyGroup.receipts
          ? _t('Receipt · ${entry.threadId}', '回执 · ${entry.threadId}')
          : _t('Answer · ${entry.threadId}', '回答 · ${entry.threadId}');
      _deliverySources[id] = entry;
      final token = _startItem(MozeVerifyItem(
        id: id,
        group: group,
        title: title,
        detail: _t('Checking…', '正在核对…'),
        state: MozeVerifyItemState.running,
      ));
      final result = group == MozeVerifyGroup.receipts
          ? await _checkReceipt(entry)
          : await _checkAnswer(entry);
      _finishItem(id, token, result);
    }
  }

  Future<void> _runFiles(int generation) async {
    List<MozePendingHandoff> rows;
    try {
      final loader = _files;
      rows = loader == null ? const [] : await loader();
    } catch (_) {
      if (_live(generation)) {
        _groupErrors[MozeVerifyGroup.files] =
            _t('Could not read pending file transfers.', '无法读取待核对的待传文件。');
      }
      return;
    }
    if (!_live(generation)) return;
    rows =
        rows.where((row) => row.workspace == workspace).toList(growable: false);
    if (rows.isEmpty) {
      _groupNotes[MozeVerifyGroup.files] = _t(
          'No pending file transfers in this workspace.', '当前工作区没有待核对的传输记录。');
      _notify();
      return;
    }
    for (final pending in rows) {
      if (!_live(generation)) return;
      final id = 'file:${pending.id}';
      final title = _t(
          'File · ${pending.requestedName}', '文件 · ${pending.requestedName}');
      _fileSources[id] = pending;
      final token = _startItem(MozeVerifyItem(
        id: id,
        group: MozeVerifyGroup.files,
        title: title,
        detail: _t('Checking landing result…', '正在核对落盘结果…'),
        state: MozeVerifyItemState.running,
      ));
      final result = await _checkFile(pending);
      _finishItem(id, token, result);
    }
  }

  int _startItem(MozeVerifyItem item) {
    final token = ++_tokenSeq;
    _tokens[item.id] = token;
    _items[item.id] = item;
    _notify();
    return token;
  }

  void _finishItem(String id, int token, MozeVerifyItem item) {
    if (_tokens[id] != token) return;
    _items[id] = item;
    _notify();
  }

  /// Rechecks one existing item without touching any other row or filter.
  Future<void> recheckItem(String id) async {
    final current = _items[id];
    if (current == null) return;
    final token = _startItem(current.copyWith(
      state: MozeVerifyItemState.running,
      detail: _t('Checking…', '正在核对…'),
    ));
    MozeVerifyItem result;
    if (current.group == MozeVerifyGroup.files) {
      final pending = _fileSources[id];
      result = pending == null
          ? _item(id, current.group, current.title, MozeVerifyItemState.failed,
              _t('The record is no longer available.', '这条记录已不可用。'))
          : await _checkFile(pending);
    } else {
      final entry = _deliverySources[id];
      result = entry == null
          ? _item(id, current.group, current.title, MozeVerifyItemState.failed,
              _t('The record is no longer available.', '这条记录已不可用。'))
          : current.group == MozeVerifyGroup.receipts
              ? await _checkReceipt(entry)
              : await _checkAnswer(entry);
    }
    if (_items.containsKey(id)) _finishItem(id, token, result);
  }

  MozeVerifyItem _item(String id, MozeVerifyGroup group, String title,
          MozeVerifyItemState state, String detail) =>
      MozeVerifyItem(
          id: id, group: group, title: title, detail: detail, state: state);

  Future<Map<String, Object?>?> _read(
      String method, Map<String, Object?> args) async {
    try {
      final raw = await _channel
          .invokeMapMethod<String, Object?>(method, args)
          .timeout(timeout);
      return raw;
    } on MissingPluginException {
      return const {'ok': false, 'unsupported': true};
    } on PlatformException catch (error) {
      final code = error.code.toLowerCase();
      return {
        'ok': false,
        if (code.contains('unsupported') || code.contains('missing'))
          'unsupported': true,
        'code': error.code,
      };
    } on TimeoutException {
      return const {'ok': false, 'code': 'timeout'};
    } catch (_) {
      return const {'ok': false, 'code': 'unavailable'};
    }
  }

  Future<MozeVerifyItem> _checkReceipt(MozeDeliveryEntry entry) async {
    final id = 'receipt:${entry.sendId}';
    final title = _t('Receipt · ${entry.threadId}', '回执 · ${entry.threadId}');
    final sendId = entry.sendId;
    if (!RegExp(r'^[A-Za-z0-9_-]{4,120}$').hasMatch(sendId)) {
      return _item(id, MozeVerifyGroup.receipts, title,
          MozeVerifyItemState.failed, _t('Invalid send id.', '发送标识无效。'));
    }
    final text = entry.text;
    if (text != null && text.trim().isNotEmpty) {
      final raw = await _read('verifyChatSend', {
        'sendWorkspace': workspace,
        'botId': entry.botId,
        'groupId': entry.groupId,
        'threadId': entry.threadId,
        'sendId': sendId,
        'text': text,
      });
      if (raw != null && raw['ok'] == true) {
        final state = '${raw['state'] ?? ''}';
        if (state == 'confirmed') {
          final messageId = raw['messageId'];
          return _item(
              id,
              MozeVerifyGroup.receipts,
              title,
              MozeVerifyItemState.ok,
              _t('Server confirmed delivery${messageId is String && messageId.isNotEmpty ? ' · $messageId' : ''}',
                  '服务端已确认送达${messageId is String && messageId.isNotEmpty ? ' · $messageId' : ''}'));
        }
        if (state == 'absent') {
          return _item(
              id,
              MozeVerifyGroup.receipts,
              title,
              MozeVerifyItemState.warning,
              _t('Server has no record of this send. Verify in the conversation.',
                  '服务端没有这次发送的记录，请回会话核对。'));
        }
        if (state == 'conflict' || state == 'cancelled') {
          return _item(
              id,
              MozeVerifyGroup.receipts,
              title,
              MozeVerifyItemState.warning,
              _t('Receipt conflict: check the conversation.', '回执冲突，请回会话核对。'));
        }
      } else if (raw == null || raw['unsupported'] != true) {
        return _item(
            id,
            MozeVerifyGroup.receipts,
            title,
            MozeVerifyItemState.warning,
            _t('Send receipt could not be verified yet.', '暂时无法核对发送回执。'));
      }
      // Older host without send-status: fall through to the read-only answer snapshot.
    }
    final recovery = await _recover(entry);
    if (recovery.kind == 'unsupported') {
      return _item(
          id,
          MozeVerifyGroup.receipts,
          title,
          MozeVerifyItemState.unsupported,
          _t('Receipt verification is unavailable on this host.',
              '当前宿主暂时无法核对发送回执。'));
    }
    if (recovery.kind != 'ok') {
      return _item(
          id,
          MozeVerifyGroup.receipts,
          title,
          MozeVerifyItemState.warning,
          _t('Receipt could not be verified right now.', '暂时无法核对发送回执。'));
    }
    if (recovery.reason == 'missing_request') {
      return _item(
          id,
          MozeVerifyGroup.receipts,
          title,
          MozeVerifyItemState.warning,
          _t('The server has not received this message.', '服务端尚未收到这条消息。'));
    }
    return _item(
        id,
        MozeVerifyGroup.receipts,
        title,
        MozeVerifyItemState.ok,
        _t('Server has this message (answer: ${recovery.state}).',
            '服务端已收到这条消息（回答状态：${recovery.state}）。'));
  }

  Future<MozeVerifyItem> _checkAnswer(MozeDeliveryEntry entry) async {
    final id = 'answer:${entry.sendId}';
    final title = _t('Answer · ${entry.threadId}', '回答 · ${entry.threadId}');
    final recovery = await _recover(entry);
    if (recovery.kind == 'unsupported') {
      return _item(
          id,
          MozeVerifyGroup.answers,
          title,
          MozeVerifyItemState.unsupported,
          _t('Answer status query is unavailable on this server.',
              '当前服务端不支持查询回答状态。'));
    }
    if (recovery.kind != 'ok') {
      return _item(
          id,
          MozeVerifyGroup.answers,
          title,
          MozeVerifyItemState.warning,
          _t('Answer state could not be checked right now.', '暂时无法核对回答最终状态。'));
    }
    final reason = recovery.reason.isEmpty ? '' : ' (${recovery.reason})';
    switch (recovery.state) {
      case 'completed':
        return _item(id, MozeVerifyGroup.answers, title, MozeVerifyItemState.ok,
            _t('Final answer completed$reason.', '回答已完成$reason。'));
      case 'generating':
        return _item(id, MozeVerifyGroup.answers, title, MozeVerifyItemState.ok,
            _t('Answer is still generating.', '回答仍在生成中。'));
      case 'interrupted':
        return _item(
            id,
            MozeVerifyGroup.answers,
            title,
            MozeVerifyItemState.warning,
            _t('Answer was interrupted$reason.', '回答已中断$reason。'));
      case 'stopped':
        return _item(
            id,
            MozeVerifyGroup.answers,
            title,
            MozeVerifyItemState.warning,
            _t('Answer was stopped$reason.', '回答已停止$reason。'));
      default:
        return _item(
            id,
            MozeVerifyGroup.answers,
            title,
            MozeVerifyItemState.warning,
            _t('Answer final state is unknown$reason.', '回答最终状态未知$reason。'));
    }
  }

  Future<_RecoveryRead> _recover(MozeDeliveryEntry entry) async {
    final raw = await _read('recoverChatAnswer', {
      'sendWorkspace': workspace,
      'botId': entry.botId,
      'groupId': entry.groupId,
      'threadId': entry.threadId,
      'sendId': entry.sendId,
      'includeSnapshot': false,
    });
    if (raw == null) return const _RecoveryRead('failed', 'unknown', '', null);
    if (raw['unsupported'] == true) {
      return const _RecoveryRead('unsupported', 'unknown', '', null);
    }
    if (raw['ok'] != true || raw['verified'] != true) {
      return const _RecoveryRead('failed', 'unknown', '', null);
    }
    final state = '${raw['state'] ?? 'unknown'}';
    final reason = '${raw['reason'] ?? ''}';
    final runId = raw['runId'] is String ? raw['runId'] as String : null;
    return _RecoveryRead('ok', state, reason, runId);
  }

  Future<MozeVerifyItem> _checkFile(MozePendingHandoff pending) async {
    final id = 'file:${pending.id}';
    final title =
        _t('File · ${pending.requestedName}', '文件 · ${pending.requestedName}');
    final raw = await _read('verifyHandoffTransfer', {
      'transferId': pending.id,
      'direction': pending.direction.wireName,
      'deviceId': pending.deviceId,
      'workspace': pending.workspace,
      'name': pending.requestedName,
      if (pending.size != null) 'size': pending.size,
    });
    if (raw == null) {
      return _item(id, MozeVerifyGroup.files, title, MozeVerifyItemState.failed,
          _t('Could not verify the file landing result.', '暂时无法核对文件落盘结果。'));
    }
    final status = '${raw['status'] ?? ''}';
    final savedName = raw['name'];
    final device = pending.deviceLabel.trim().isNotEmpty
        ? pending.deviceLabel.trim()
        : pending.deviceId;
    switch (status) {
      case 'found':
      case 'saved':
      case 'confirmed':
        return _item(
            id,
            MozeVerifyGroup.files,
            title,
            MozeVerifyItemState.ok,
            _t('Saved on $device${savedName is String && savedName.isNotEmpty ? ' as $savedName' : ''}',
                '已保存到 $device${savedName is String && savedName.isNotEmpty ? '（$savedName）' : ''}'));
      case 'not_found':
      case 'missing':
        return _item(
            id,
            MozeVerifyGroup.files,
            title,
            MozeVerifyItemState.failed,
            _t('Confirmed not found on the other device.', '已确认对端没有保存这份文件。'));
      case 'processing':
        return _item(
            id,
            MozeVerifyGroup.files,
            title,
            MozeVerifyItemState.warning,
            _t('Still processing on the other device.', '对端仍在处理中。'));
      case 'offline':
        return _item(
            id,
            MozeVerifyGroup.files,
            title,
            MozeVerifyItemState.warning,
            _t('The other device is offline; landing is still unverified.',
                '对端设备离线，落盘结果仍待核实。'));
      case 'unsupported':
        return _item(
            id,
            MozeVerifyGroup.files,
            title,
            MozeVerifyItemState.unsupported,
            _t('This host cannot verify file landing yet.',
                '当前宿主暂时无法核对文件落盘结果。'));
      case 'needs_reselect':
      case 'permission':
      case 'expired':
      case 'revoked':
      case 'unpaired':
        return _item(
            id,
            MozeVerifyGroup.files,
            title,
            MozeVerifyItemState.failed,
            _t('Permission is no longer available; choose the file again to transfer.',
                '访问资格已失效，请重新选择文件。'));
      case 'mismatch':
      case 'identity_mismatch':
      case 'workspace_changed':
        return _item(
            id,
            MozeVerifyGroup.files,
            title,
            MozeVerifyItemState.warning,
            _t('The record does not match this workspace or device.',
                '记录与当前工作区或设备不一致，无法自动核对。'));
      default:
        return _item(
            id,
            MozeVerifyGroup.files,
            title,
            MozeVerifyItemState.failed,
            _t('File landing could not be verified.', '暂时无法核对文件落盘结果。'));
    }
  }
}

/// Bottom sheet with the three independent groups, cancellation, partial
/// failure reporting and per-item recheck. Read-only by construction.
class MozeWorkspaceVerifySheet extends StatefulWidget {
  const MozeWorkspaceVerifySheet(
      {super.key,
      required this.controller,
      required this.text,
      this.onLocateItem});
  final MozeWorkspaceVerifyController controller;
  final String Function(String en, String zh) text;

  /// Navigates to the concrete message, task or pending transfer. The sheet
  /// closes first; this callback never sends, retries or marks anything.
  final Future<void> Function(MozeVerifyItem item, MozeDeliveryEntry? delivery,
      MozePendingHandoff? pending)? onLocateItem;

  @override
  State<MozeWorkspaceVerifySheet> createState() =>
      _MozeWorkspaceVerifySheetState();
}

class _MozeWorkspaceVerifySheetState extends State<MozeWorkspaceVerifySheet> {
  @override
  void initState() {
    super.initState();
    unawaited(widget.controller.verifyAll());
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.text;
    final zh = t('en', 'zh') == 'zh';
    final scheme = Theme.of(context).colorScheme;
    return SafeArea(
      key: const ValueKey('workspace-verify-sheet'),
      top: false,
      child: ListenableBuilder(
        listenable: widget.controller,
        builder: (context, _) {
          final c = widget.controller;
          return FractionallySizedBox(
            heightFactor: 0.86,
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 8, 4),
                    child: Row(children: [
                      Expanded(
                        child: Text(
                          t('Verify this workspace', '核对当前工作区'),
                          style:
                              AppTextStyle.title3.of(context, emphasized: true),
                        ),
                      ),
                      IconButton(
                        key: const ValueKey('workspace-verify-close'),
                        tooltip: t('Close', '关闭'),
                        onPressed: () => Navigator.pop(context),
                        icon: const Icon(Icons.close),
                      ),
                    ]),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                    child: Text(
                      t(
                        'Read-only check of message receipts, answer final state and file landing results. Nothing is sent, continued, retried, uploaded or marked read.',
                        '只读核对消息回执、回答最终状态和文件落盘结果。不会发送、继续生成、重试、重新上传或标记已读。',
                      ),
                      style: MozeStyle.metadata(context),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                    child: Wrap(spacing: 8, runSpacing: 6, children: [
                      if (c.running)
                        OutlinedButton.icon(
                          key: const ValueKey('workspace-verify-cancel'),
                          onPressed: c.cancel,
                          icon:
                              const Icon(Icons.stop_circle_outlined, size: 18),
                          label: Text(t('Cancel', '取消')),
                        ),
                      FilledButton.tonalIcon(
                        key: const ValueKey('workspace-verify-recheck'),
                        onPressed:
                            c.running ? null : () => unawaited(c.verifyAll()),
                        icon: const Icon(Icons.refresh, size: 18),
                        label: Text(t('Check all again', '全部重新核对')),
                      ),
                    ]),
                  ),
                  if (c.cancelled)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
                      child: Text(
                        t('Verification was cancelled. Results below are incomplete.',
                            '已取消核对，以下结果并不完整。'),
                        key: const ValueKey('workspace-verify-cancelled'),
                        style: MozeStyle.metadata(context)
                            .copyWith(color: scheme.error),
                      ),
                    ),
                  const Divider(height: 1),
                  Expanded(
                    child: ListView(
                      padding: const EdgeInsets.fromLTRB(16, 10, 16, 24),
                      children: [
                        for (final group in MozeVerifyGroup.values)
                          _groupSection(context, t, zh, c, group, scheme),
                        if (c.hasRun && !c.running)
                          Padding(
                            padding: const EdgeInsets.fromLTRB(0, 4, 0, 0),
                            child: Text(
                              () {
                                final stale = c.sourcesNotUpdated;
                                final staleText = stale.isEmpty
                                    ? t('all sources updated', '全部来源已更新')
                                    : t(
                                        'not updated: ${stale.map((g) => _groupLabel(t, g)).join(", ")}',
                                        '未更新来源：${stale.map((g) => _groupLabel(t, g)).join("、")}');
                                return t(
                                  'Resolved ${c.resolvedCount} · needs manual follow-up ${c.manualCount} · $staleText',
                                  '已解决 ${c.resolvedCount} 项 · 待人工处理 ${c.manualCount} 项 · $staleText',
                                );
                              }(),
                              key: const ValueKey('workspace-verify-summary'),
                              style: MozeStyle.metadata(context)
                                  .copyWith(color: scheme.onSurfaceVariant),
                            ),
                          ),
                      ],
                    ),
                  ),
                ]),
          );
        },
      ),
    );
  }

  Widget _groupSection(
    BuildContext context,
    String Function(String, String) t,
    bool zh,
    MozeWorkspaceVerifyController c,
    MozeVerifyGroup group,
    ColorScheme scheme,
  ) {
    final title = switch (group) {
      MozeVerifyGroup.receipts => t('Message receipts', '消息回执'),
      MozeVerifyGroup.answers => t('Answer final state', '回答最终状态'),
      MozeVerifyGroup.files => t('File landing results', '文件落盘结果'),
    };
    final items = c.itemsFor(group);
    final note = c.groupNote(group);
    final error = c.groupError(group);
    return Padding(
      key: ValueKey('workspace-verify-group-${group.name}'),
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Expanded(
            child: Text(title,
                style: AppTextStyle.subheadline.of(context, emphasized: true)),
          ),
          if (c.groupRunning(group))
            const SizedBox.square(
                dimension: 16,
                child: CircularProgressIndicator(strokeWidth: 2)),
        ]),
        if (error != null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(error,
                key: ValueKey('workspace-verify-error-${group.name}'),
                style:
                    MozeStyle.metadata(context).copyWith(color: scheme.error)),
          ),
        if (note != null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(note,
                key: ValueKey('workspace-verify-note-${group.name}'),
                style: MozeStyle.metadata(context)),
          ),
        for (final item in items)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: DecoratedBox(
              key: ValueKey('workspace-verify-item-${item.id}'),
              decoration: BoxDecoration(
                color: SurfaceLevel.card.colorOf(scheme),
                borderRadius: BorderRadius.circular(AppCorner.sm),
              ),
              child: InkWell(
                key: ValueKey('workspace-verify-locate-${item.id}'),
                onTap: widget.onLocateItem == null || item.running
                    ? null
                    : () {
                        final delivery = c.deliveryForItem(item.id);
                        final pending = c.pendingForItem(item.id);
                        Navigator.of(context).pop();
                        unawaited(widget.onLocateItem!(
                            item, delivery, pending));
                      },
                child: Padding(
                padding: const EdgeInsets.fromLTRB(10, 8, 4, 8),
                child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: AppIcon(
                          switch (item.state) {
                            MozeVerifyItemState.ok =>
                              Icons.check_circle_outline,
                            MozeVerifyItemState.warning =>
                              Icons.warning_amber_rounded,
                            MozeVerifyItemState.failed => Icons.error_outline,
                            MozeVerifyItemState.unsupported =>
                              Icons.help_outline,
                            MozeVerifyItemState.cancelled =>
                              Icons.cancel_outlined,
                            MozeVerifyItemState.running =>
                              Icons.hourglass_empty,
                          },
                          size: 18,
                          color: switch (item.state) {
                            MozeVerifyItemState.ok => scheme.primary,
                            MozeVerifyItemState.warning =>
                              MozeStyle.color(context, MozeTone.attention),
                            MozeVerifyItemState.failed => scheme.error,
                            _ => scheme.onSurfaceVariant,
                          },
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(item.title,
                                  style: MozeStyle.title(context)
                                      .copyWith(fontSize: 14)),
                              Text(item.detail,
                                  style: MozeStyle.metadata(context)),
                            ]),
                      ),
                      TextButton(
                        key: ValueKey('workspace-verify-recheck-${item.id}'),
                        onPressed: item.running
                            ? null
                            : () => unawaited(c.recheckItem(item.id)),
                        child: Text(t('Recheck', '重查')),
                      ),
                    ]),
              ),
              ),
            ),
          ),
      ]),
    );
  }
}

String _groupLabel(String Function(String en, String zh) t,
        MozeVerifyGroup group) =>
    switch (group) {
      MozeVerifyGroup.receipts => t('message receipts', '消息回执'),
      MozeVerifyGroup.answers => t('answer final state', '回答最终状态'),
      MozeVerifyGroup.files => t('file landing results', '文件落盘结果'),
    };

Future<void> showMozeWorkspaceVerifySheet(
  BuildContext context, {
  required MozeWorkspaceVerifyController controller,
  required String Function(String en, String zh) text,
  Future<void> Function(MozeVerifyItem item, MozeDeliveryEntry? delivery,
          MozePendingHandoff? pending)?
      onLocateItem,
}) {
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => MozeWorkspaceVerifySheet(
        controller: controller, text: text, onLocateItem: onLocateItem),
  );
}
