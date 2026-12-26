import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'features/v070/island_shell_700.dart';
import 'handoff_history.dart';
import 'widgets/mobile_file_line.dart';
import 'widgets/moze_handoff_history.dart';
import 'workspace_scope.dart';
import 'core/moze_diagnostics_log.dart';

String _handoffWorkspaceScope() => WorkspaceScope.pinnedScope ?? 'local';

const _channel = MethodChannel('com.openmausbot.android/frontend');
String _t(BuildContext context, String en, String zh) =>
    Localizations.localeOf(context).languageCode == 'zh' ? zh : en;

enum MozeRemoteTransferPhase {
  waiting,
  uploading,
  completed,
  partial,
  interrupted,
}

enum MozeRemoteTransferItemState {
  waiting,
  uploading,
  saved,
  failed,
  unknown,
  unprocessed,
  stopped,
  expired,
}

@immutable
class MozeRemoteTransferItemSnapshot {
  const MozeRemoteTransferItemSnapshot({
    required this.name,
    required this.displayName,
    required this.state,
    required this.bytes,
    required this.size,
    required this.uploading,
    this.error,
    this.progressUnavailable = false,
  });

  final String name;
  final String displayName;
  final MozeRemoteTransferItemState state;
  final int bytes;
  final int? size;
  final bool uploading;
  final String? error;
  final bool progressUnavailable;
}

@immutable
class MozeRemoteTransferSnapshot {
  const MozeRemoteTransferSnapshot({
    required this.token,
    required this.deviceId,
    required this.deviceLabel,
    required this.workspace,
    required this.phase,
    required this.items,
    required this.activeIndex,
    required this.cancelling,
    required this.cleanupFailed,
  });

  final int token;
  final String deviceId;
  final String deviceLabel;
  final String workspace;
  final MozeRemoteTransferPhase phase;
  final List<MozeRemoteTransferItemSnapshot> items;
  final int activeIndex;
  final bool cancelling;
  final bool cleanupFailed;

  bool get busy => phase == MozeRemoteTransferPhase.uploading;
  int get totalCount => items.length;
  int get savedCount => items
      .where((item) => item.state == MozeRemoteTransferItemState.saved)
      .length;
  int get retryableCount => items
      .where((item) => const {
            MozeRemoteTransferItemState.failed,
            MozeRemoteTransferItemState.unknown,
            MozeRemoteTransferItemState.unprocessed,
            MozeRemoteTransferItemState.stopped,
          }.contains(item.state))
      .length;
  MozeRemoteTransferItemSnapshot? get activeItem =>
      activeIndex >= 0 && activeIndex < items.length
          ? items[activeIndex]
          : null;
  int get uploadedBytes {
    if (activeItem != null && activeItem!.uploading) {
      return activeItem!.bytes +
          items
              .where((item) =>
                  item.state == MozeRemoteTransferItemState.saved &&
                  item.size != null)
              .fold<int>(0, (sum, item) => sum + item.size!);
    }
    return items.fold<int>(
        0,
        (sum, item) =>
            sum +
            (item.state == MozeRemoteTransferItemState.saved &&
                    item.size != null
                ? item.size!
                : 0));
  }

  int? get totalBytes {
    if (items.isEmpty || items.any((item) => item.size == null)) return null;
    return items.fold<int>(0, (sum, item) => sum + item.size!);
  }

  double? get fraction {
    final total = totalBytes;
    if (total == null || total <= 0) return null;
    return (uploadedBytes / total).clamp(0.0, 1.0);
  }
}

/// Live, read-only projection of the real native transfer. The upload panel
/// owns the single upload state; remote desktop widgets only observe it and
/// invoke the same cancel path as the panel.
class MozeRemoteTransferMonitor extends ChangeNotifier {
  MozeRemoteTransferMonitor._();
  static final MozeRemoteTransferMonitor shared = MozeRemoteTransferMonitor._();

  int _nextToken = 0;
  MozeRemoteTransferSnapshot? _snapshot;
  VoidCallback? _stop;

  MozeRemoteTransferSnapshot? get snapshot => _snapshot;
  int issueToken() => ++_nextToken;

  void publish(MozeRemoteTransferSnapshot snapshot, {VoidCallback? onStop}) {
    _snapshot = snapshot;
    if (onStop != null) _stop = onStop;
    notifyListeners();
  }

  Future<void> requestStop() async {
    _stop?.call();
  }

  void clear(int token) {
    if (_snapshot?.token != token) return;
    _snapshot = null;
    _stop = null;
    notifyListeners();
  }

  void resetForTest() {
    _snapshot = null;
    _stop = null;
    _nextToken = 0;
    notifyListeners();
  }
}

Future<bool> _bestEffortCancel() async {
  try {
    await _channel.invokeMethod<void>('cancelDesktopUpload');
    return false;
  } catch (_) {
    return true;
  }
}

/// Opens the system picker and returns validated, still-owned handles. A null
/// result means cancelled, unavailable or invalid; user-visible errors are
/// reported here so inline and modal callers share the same failure paths.
Future<List<Map>?> pickDesktopFilesData(BuildContext context) async {
  List<Object?>? picked;
  try {
    picked = await _channel.invokeListMethod<Object?>('pickDesktopFiles');
  } on MissingPluginException {
    return null;
  } on PlatformException catch (error) {
    if (!context.mounted) return null;
    final busy = error.code == 'desktop_busy';
    final detail = error.message?.trim() ?? '';
    final message = busy
        ? _t(context, 'Another transfer is already running.', '已有文件正在传输。')
        : detail.isNotEmpty && error.code != 'desktop_picker'
            ? detail
            : _t(context, 'Could not open the file picker.', '无法打开文件选择器。');
    ScaffoldMessenger.maybeOf(context)
        ?.showSnackBar(SnackBar(content: Text(message)));
    return null;
  }
  // A null or empty list is the picker's normal cancel result.
  if (picked == null || picked.isEmpty) return null;
  final files = <Map>[];
  for (final raw in picked) {
    if (raw is! Map) continue;
    final handle = raw['handle'];
    final name = raw['name'];
    if (handle is! String || handle.isEmpty) continue;
    if (name is! String || name.isEmpty) continue;
    files.add(raw);
  }
  if (files.isEmpty) {
    await _bestEffortCancel();
    if (context.mounted) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
          content: Text(_t(
              context, 'The selected files could not be read.', '所选文件无法读取。'))));
    }
    return null;
  }
  if (!context.mounted) {
    await _bestEffortCancel();
    return null;
  }
  return files;
}

Future<void> pickDesktopFiles(BuildContext context, String id, String label,
    {String? resumePendingId,
    String? artifactRef,
    String? sourceTask,
    String? sourceDevice}) async {
  final files = await pickDesktopFilesData(context);
  if (files == null || !context.mounted) return;
  final workspace = _handoffWorkspaceScope();
  var cleanupFailed = false;
  try {
    final result = await showDialog<_UploadDialogResult>(
      context: context,
      barrierDismissible: false,
      builder: (_) => MozeDesktopUploadPanel(
        id,
        label,
        files,
        workspace: workspace,
        resumePendingId: resumePendingId,
        artifactRef: artifactRef,
        sourceTask: sourceTask,
        sourceDevice: sourceDevice,
      ),
    );
    cleanupFailed = result?.cleanupFailed == true;
  } finally {
    cleanupFailed = (await _bestEffortCancel()) || cleanupFailed;
  }
  if (cleanupFailed && context.mounted) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
        content: Text(_t(
            context,
            'The Mac did not confirm cleanup. Check Downloads/Moze on the Mac.',
            'Mac 未确认已清理传输，请检查 Mac 上的「下载/Moze」。'))));
  }
}

enum _ItemStatus {
  pending,
  uploading,
  saved,
  failed,
  unknown,
  unprocessed,
  cancelled,
  expired,
}

class _UploadItem {
  _UploadItem({
    required this.handle,
    required this.name,
    required this.size,
    required this.modified,
  });
  final String handle;
  final String name;
  final int? size;
  final int? modified;
  _ItemStatus status = _ItemStatus.pending;
  String? savedName;
  String? error;
  String? transferId;
  int bytes = 0;
  bool progressUnavailable = false;

  bool get canRetry =>
      status == _ItemStatus.failed ||
      status == _ItemStatus.unknown ||
      status == _ItemStatus.unprocessed ||
      status == _ItemStatus.cancelled;

  void resetForRetry() {
    status = _ItemStatus.pending;
    savedName = null;
    error = null;
    bytes = 0;
    progressUnavailable = false;
  }
}

class _UploadException implements Exception {
  const _UploadException(this.kind, [this.detail = '']);
  final String kind;
  final String detail;

  static const _kinds = {
    'expired',
    'cancelled',
    'peer_rejected',
    'offline',
    'unknown',
    'timeout',
    'open_failed',
    'size_changed',
    'too_large',
    'receipt',
    'verify_failed',
    'failed',
    'busy',
    'unpaired',
    'revoked',
  };

  factory _UploadException.fromPlatform(PlatformException error) {
    final message = error.message ?? '';
    final colon = message.indexOf(':');
    if (colon > 0) {
      final prefix = message.substring(0, colon);
      if (_kinds.contains(prefix)) {
        return _UploadException(prefix, message.substring(colon + 1));
      }
    }
    if (error.code == 'desktop_busy') return const _UploadException('busy');
    if (error.code == 'desktop_cancelled') {
      return const _UploadException('cancelled');
    }
    if (message.contains('过期') || message.contains('重新选择')) {
      return const _UploadException('expired');
    }
    if (message.contains('取消')) return const _UploadException('cancelled');
    if (message.contains('校验失败') || message.contains('拒绝')) {
      return const _UploadException('peer_rejected');
    }
    return _UploadException('failed', message);
  }

  String localized(BuildContext context) {
    switch (kind) {
      case 'expired':
        return _t(context, 'File access expired. Pick the files again.',
            '文件访问已过期，请重新选择。');
      case 'peer_rejected':
        return _t(context, 'The Mac rejected this file.', 'Mac 拒绝了这个文件。');
      case 'unknown':
        return detail.trim().isNotEmpty
            ? _t(context, 'Connection lost ($detail). Retry checks the Mac first.',
                '连接中断（$detail），重试时会先核对 Mac。')
            : _t(context, 'Connection lost. Retry checks the Mac first.',
                '连接中断，重试时会先核对 Mac。');
      case 'offline':
        return detail.trim().isNotEmpty
            ? _t(context, 'Could not reach the Mac ($detail). Retry when ready.',
                '连不上 Mac（$detail），请检查连接后重试。')
            : _t(
                context,
                'Could not reach the Mac. Check the connection and retry.',
                '连不上 Mac，请检查连接后重试。');
      case 'open_failed':
        return _t(context, 'Cannot open the selected file.', '无法打开所选文件。');
      case 'size_changed':
        return _t(context, 'The file changed. Pick it again.', '文件已变化，请重新选择。');
      case 'too_large':
        return _t(context, 'Files must be 1 GiB or smaller.', '单个文件不能超过 1 GB。');
      case 'receipt':
      case 'verify_failed':
        return _t(
            context,
            'The upload result is unconfirmed. Retry checks the Mac first.',
            '上传结果未确认，重试时会先核对 Mac。');
      case 'cancelled':
        return _t(context, 'Stopped', '已停止');
      case 'busy':
        return _t(context, 'Another transfer is already running.', '已有文件正在传输。');
      case 'unpaired':
        return _t(
            context,
            'This Mac is no longer paired. Pair it again before uploading.',
            '这台 Mac 已解除配对，请重新配对后再上传。');
      case 'revoked':
        return _t(
            context,
            'Access to this Mac was revoked. Pair it again before uploading.',
            '这台 Mac 的配对授权已撤销，请重新配对后再上传。');
      default:
        return _t(
            context,
            'Upload failed. Check the connection and Mac version.',
            '上传失败，请检查连接和 Mac 版本。');
    }
  }
}

class _UploadDialogResult {
  const _UploadDialogResult({required this.cleanupFailed});
  final bool cleanupFailed;
}

/// Upload surface used both as the legacy modal dialog and as the inline
/// remote-desktop transfer island. Both modes share the same idempotent,
/// receipt-first native flow and publish the same live progress monitor.
class MozeDesktopUploadPanel extends StatefulWidget {
  const MozeDesktopUploadPanel(this.id, this.label, this.files,
      {this.workspace = 'local',
      this.resumePendingId,
      this.artifactRef,
      this.sourceTask,
      this.sourceDevice,
      this.modal = true,
      this.collapsed = false,
      this.onToggleCollapsed,
      this.onClose,
      this.onReupload,
      super.key});
  final String id;
  final String label;
  final List<Map> files;
  final String workspace;
  final String? resumePendingId;
  final String? artifactRef;
  final String? sourceTask;
  final String? sourceDevice;
  final bool modal;
  final bool collapsed;
  final VoidCallback? onToggleCollapsed;
  final VoidCallback? onClose;
  final Future<void> Function(String pendingId)? onReupload;
  @override
  State<MozeDesktopUploadPanel> createState() => _MozeDesktopUploadPanelState();
}

class _MozeDesktopUploadPanelState extends State<MozeDesktopUploadPanel> {
  final _items = <_UploadItem>[];
  int _transferToken = 0;
  bool _started = false;
  bool _busy = false;
  bool _cancelRequested = false;
  bool _finished = false;
  bool _cleanupFailed = false;
  bool _progressAnomaly = false;
  bool _resumeApplied = false;
  int _activeIndex = -1;
  Timer? _pollTimer;
  String? _error;
  final FocusNode _panelFocus = FocusNode(debugLabel: 'remote-upload-panel');
  final FocusNode _toggleFocus = FocusNode(debugLabel: 'remote-upload-toggle');

  @override
  void didUpdateWidget(covariant MozeDesktopUploadPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.collapsed && !widget.collapsed && !widget.modal) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _panelFocus.requestFocus();
      });
    }
  }

  void _toggleCollapsed() {
    final willCollapse = !widget.collapsed;
    widget.onToggleCollapsed?.call();
    if (willCollapse) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _toggleFocus.requestFocus();
      });
    }
  }

  Future<void> _safeLedger(Future<void> Function() action) async {
    try {
      await action();
    } catch (e, st) {
          // Ledger bookkeeping must never change a real upload result.
          mozeLog.warn('remote_file_transfer', 'caught exception in remote_file_transfer.action', e, st);
        }
  }

  Future<void> _recordUploadFailure(
      MozeHandoffLedger ledger, String pendingId, String kind) async {
    await _safeLedger(() async {
      if (kind == 'expired') {
        await ledger.markPendingNeedsReselect(pendingId);
      } else if (!const {'unknown', 'receipt', 'verify_failed', 'timeout'}
          .contains(kind)) {
        // The Mac definitely did not save this file: do not leave a pending
        // entry that would later look like an unconfirmed save.
        await ledger.removePending(pendingId);
      }
      // Unknown/receipt/timeout stay as unconfirmed pending transfers so the
      // original transfer id can verify saved state before any retry.
    });
  }

  @override
  void initState() {
    super.initState();
    _transferToken = MozeRemoteTransferMonitor.shared.issueToken();
    for (final file in widget.files) {
      final handle = file['handle'];
      if (handle is! String || handle.isEmpty) continue;
      _items.add(_UploadItem(
        handle: handle,
        name: file['name'] is String && (file['name'] as String).isNotEmpty
            ? file['name'] as String
            : 'File',
        size: file['size'] is int && (file['size'] as int) >= 0
            ? file['size'] as int
            : null,
        modified: (file['modified'] as num?)?.toInt(),
      ));
    }
    // Publishing during the first build would notify the page that just
    // inserted this panel and trigger a setState-during-build. The ready state
    // is still observable on the next frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _publishTransfer();
    });
  }

  @override
  void dispose() {
    _stopPolling();
    if (_busy) unawaited(_bestEffortCancel());
    MozeRemoteTransferMonitor.shared.clear(_transferToken);
    _panelFocus.dispose();
    _toggleFocus.dispose();
    super.dispose();
  }

  MozeRemoteTransferItemState _publicState(_ItemStatus status) {
    return switch (status) {
      _ItemStatus.pending => MozeRemoteTransferItemState.waiting,
      _ItemStatus.uploading => MozeRemoteTransferItemState.uploading,
      _ItemStatus.saved => MozeRemoteTransferItemState.saved,
      _ItemStatus.failed => MozeRemoteTransferItemState.failed,
      _ItemStatus.unknown => MozeRemoteTransferItemState.unknown,
      _ItemStatus.unprocessed => MozeRemoteTransferItemState.unprocessed,
      _ItemStatus.cancelled => MozeRemoteTransferItemState.stopped,
      _ItemStatus.expired => MozeRemoteTransferItemState.expired,
    };
  }

  MozeRemoteTransferSnapshot _buildSnapshot() {
    final items = _items
        .map((item) => MozeRemoteTransferItemSnapshot(
              name: item.name,
              displayName:
                  item.status == _ItemStatus.saved && item.savedName != null
                      ? item.savedName!
                      : item.name,
              state: _publicState(item.status),
              bytes: item.bytes,
              size: item.size,
              uploading: item.status == _ItemStatus.uploading && _busy,
              error: item.error,
              progressUnavailable: item.progressUnavailable,
            ))
        .toList(growable: false);
    final saved = items
        .where((item) => item.state == MozeRemoteTransferItemState.saved)
        .length;
    final phase = _busy
        ? MozeRemoteTransferPhase.uploading
        : !_started
            ? MozeRemoteTransferPhase.waiting
            : saved == items.length
                ? MozeRemoteTransferPhase.completed
                : saved > 0
                    ? MozeRemoteTransferPhase.partial
                    : MozeRemoteTransferPhase.interrupted;
    return MozeRemoteTransferSnapshot(
      token: _transferToken,
      deviceId: widget.id,
      deviceLabel: widget.label,
      workspace: widget.workspace,
      phase: phase,
      items: items,
      activeIndex: _activeIndex,
      cancelling: _cancelRequested,
      cleanupFailed: _cleanupFailed,
    );
  }

  void _publishTransfer() {
    if (!mounted) return;
    MozeRemoteTransferMonitor.shared.publish(
      _buildSnapshot(),
      onStop: _requestCancel,
    );
  }

  void _stopPolling() {
    _pollTimer?.cancel();
    _pollTimer = null;
  }

  void _startPolling(_UploadItem item) {
    _stopPolling();
    _pollTimer = Timer.periodic(
        const Duration(milliseconds: 350), (_) => unawaited(_progress(item)));
  }

  Future<void> _progress(_UploadItem item) async {
    final index = _activeIndex;
    if (!mounted ||
        !_busy ||
        _cancelRequested ||
        index < 0 ||
        index >= _items.length ||
        !identical(_items[index], item) ||
        item.status != _ItemStatus.uploading ||
        item.progressUnavailable) {
      _stopPolling();
      return;
    }
    int? bytes;
    var failed = false;
    try {
      bytes = await _channel
          .invokeMethod<int>('desktopUploadProgress', {'handle': item.handle});
    } catch (_) {
      failed = true;
    }
    if (!mounted ||
        !_busy ||
        _cancelRequested ||
        _activeIndex != index ||
        !identical(_items[index], item) ||
        item.status != _ItemStatus.uploading) {
      return;
    }
    final size = item.size;
    final anomaly = failed ||
        bytes == null ||
        bytes < 0 ||
        (size != null && bytes > size) ||
        bytes < item.bytes;
    if (anomaly) {
      _stopPolling();
      setState(() {
        item.progressUnavailable = true;
        _progressAnomaly = true;
      });
      _publishTransfer();
      return;
    }
    if (bytes != item.bytes) {
      setState(() => item.bytes = bytes!);
      _publishTransfer();
    }
  }

  void _markUnprocessed() {
    for (final item in _items) {
      if (item.status == _ItemStatus.pending) {
        item.status = _ItemStatus.unprocessed;
        item.error = null;
      }
    }
  }

  Future<void> _start() async {
    if (_busy) return;
    if (_finished) {
      for (final item in _items) {
        if (item.canRetry) item.resetForRetry();
      }
    }
    if (!_items.any((item) => item.status == _ItemStatus.pending)) return;
    setState(() {
      _started = true;
      _busy = true;
      _cancelRequested = false;
      _finished = false;
      _error = null;
      _progressAnomaly = false;
    });
    _publishTransfer();
    final ledger = MozeHandoffLedger.instance;
    try {
      for (var i = 0; i < _items.length; i++) {
        final item = _items[i];
        if (item.status != _ItemStatus.pending) continue;
        if (_cancelRequested || !mounted) {
          _markUnprocessed();
          break;
        }
        _activeIndex = i;
        final reselect = widget.resumePendingId != null && !_resumeApplied;
        if (reselect) _resumeApplied = true;
        final externalPendingId = reselect ? widget.resumePendingId : null;
        final pendingId =
            externalPendingId ?? (item.transferId ??= newHandoffTransferId());
        item.transferId = pendingId;
        final activeToken = ledger.beginActiveTransfer();
        await _safeLedger(() async {
          await ledger.trackPending(
            id: pendingId,
            direction: MozeHandoffDirection.phoneToMac,
            workspace: widget.workspace,
            deviceId: widget.id,
            deviceLabel: widget.label,
            requestedName: item.name,
            size: item.size,
          );
        });
        if (!mounted) {
          ledger.endActiveTransfer(activeToken);
          return;
        }
        setState(() {
          item.status = _ItemStatus.uploading;
          item.bytes = 0;
          item.error = null;
          item.progressUnavailable = false;
          _progressAnomaly = false;
        });
        _publishTransfer();
        _startPolling(item);
        try {
          final result = await _channel
              .invokeMapMethod<String, Object?>('uploadDesktopFile', {
            'id': widget.id,
            'handle': item.handle,
            'transferId': pendingId,
            'workspace': widget.workspace,
          });
          if (!mounted) return;
          final savedName = result?['name'];
          final savedRaw = result?['size'];
          final savedSize = savedRaw is num ? savedRaw.toInt() : null;
          final validReceipt = savedName is String &&
              mozeValidHandoffName(savedName) &&
              savedSize != null &&
              savedSize >= 0;
          if (!validReceipt) {
            if (_cancelRequested) {
              item.status = _ItemStatus.cancelled;
              _markUnprocessed();
              setState(() {});
              _publishTransfer();
              await _safeLedger(() => ledger.removePending(pendingId));
              break;
            }
            throw const _UploadException('receipt');
          }
          // A real saved receipt wins over a concurrent stop: the Mac already
          // wrote the file, so it must be recorded instead of hidden.
          final rawSha = result?['sha256'];
          final cleanSha =
              rawSha is String && RegExp(r'^[a-f0-9]{64}$').hasMatch(rawSha)
                  ? rawSha
                  : null;
          final rawUploadId = result?['uploadId'];
          final uploadId = rawUploadId is String &&
                  RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(rawUploadId)
              ? rawUploadId
              : null;
          final rawTx = result?['transferId'];
          final mappedTx =
              uploadId != null && rawTx == pendingId ? pendingId : null;
          final recovered =
              externalPendingId != null || result?['recovered'] == true;
          item
            ..status = _ItemStatus.saved
            ..savedName = savedName
            ..error = null
            ..bytes = savedSize;
          setState(() {});
          _publishTransfer();
          await _safeLedger(() async {
            final recorded = await ledger.recordPhoneToMacReceipt(
              macId: widget.id,
              macLabel: widget.label,
              workspace: widget.workspace,
              requestedName: item.name,
              savedName: savedName,
              size: savedSize,
              sha256: cleanSha,
              transferId: mappedTx,
              uploadId: mappedTx == null ? null : uploadId,
              pendingId: pendingId,
              recovered: recovered,
            );
            if (recorded == null) {
              // A receipt without a valid identity is still a saved file, but
              // the unconfirmed pending marker must not linger after success.
              await ledger.removePending(pendingId);
            } else if (widget.artifactRef != null &&
                mozeValidHandoffArtifactRef(widget.artifactRef)) {
              await ledger.linkRecordArtifact(
                recorded.id,
                artifactRef: widget.artifactRef!,
                sourceTask: widget.sourceTask,
                sourceDevice: widget.sourceDevice,
              );
            }
          });
          if (_cancelRequested) {
            _markUnprocessed();
            setState(() {});
            _publishTransfer();
            break;
          }
        } on _UploadException catch (failure) {
          if (!mounted) return;
          if (_cancelRequested || failure.kind == 'cancelled') {
            item.status = _ItemStatus.cancelled;
            item.error = null;
            _markUnprocessed();
            setState(() {});
            _publishTransfer();
            await _safeLedger(() => ledger.removePending(pendingId));
            break;
          }
          item.status = switch (failure.kind) {
            'expired' => _ItemStatus.expired,
            'unknown' ||
            'receipt' ||
            'verify_failed' ||
            'timeout' =>
              _ItemStatus.unknown,
            _ => _ItemStatus.failed,
          };
          item.error = failure.localized(context);
          _markUnprocessed();
          setState(() {});
          _publishTransfer();
          await _recordUploadFailure(ledger, pendingId, failure.kind);
          break;
        } on PlatformException catch (error) {
          if (!mounted) return;
          final failure = _UploadException.fromPlatform(error);
          if (_cancelRequested || failure.kind == 'cancelled') {
            item.status = _ItemStatus.cancelled;
            item.error = null;
            _markUnprocessed();
            setState(() {});
            _publishTransfer();
            await _safeLedger(() => ledger.removePending(pendingId));
            break;
          }
          item.status = switch (failure.kind) {
            'expired' => _ItemStatus.expired,
            'unknown' ||
            'receipt' ||
            'verify_failed' ||
            'timeout' =>
              _ItemStatus.unknown,
            _ => _ItemStatus.failed,
          };
          item.error = failure.localized(context);
          _markUnprocessed();
          setState(() {});
          _publishTransfer();
          await _recordUploadFailure(ledger, pendingId, failure.kind);
          break;
        } on MissingPluginException {
          if (!mounted) return;
          item.status = _ItemStatus.failed;
          item.error =
              _t(context, 'Upload is unavailable on this build.', '此版本不支持上传。');
          _markUnprocessed();
          setState(() {});
          _publishTransfer();
          await _safeLedger(() => ledger.removePending(pendingId));
          break;
        } catch (_) {
          if (!mounted) return;
          item.status = _ItemStatus.unknown;
          item.error = _t(
              context,
              'Connection lost. Retry checks the Mac first.',
              '连接中断，重试时会先核对 Mac。');
          _markUnprocessed();
          setState(() {});
          _publishTransfer();
          // Leave the pending entry unconfirmed for verify-by-id recovery.
          break;
        } finally {
          _stopPolling();
          _activeIndex = -1;
          ledger.endActiveTransfer(activeToken);
        }
      }
    } finally {
      _stopPolling();
      if (mounted) {
        setState(() {
          _busy = false;
          _finished = true;
        });
        _publishTransfer();
      }
    }
  }

  void _requestCancel() {
    if (!mounted) return;
    _stopPolling();
    if (!_cancelRequested) {
      setState(() {
        _cancelRequested = true;
        _markUnprocessed();
      });
      _publishTransfer();
    }
    // Stop is repeatable and the native cancel call is idempotent. A cleanup
    // failure is recorded separately and never replaces the upload results.
    unawaited(_bestEffortCancel().then((failed) {
      if (failed && mounted) {
        setState(() => _cleanupFailed = true);
        _publishTransfer();
      }
    }));
  }

  Future<void> _close() async {
    _stopPolling();
    final failed = await _bestEffortCancel();
    if (!mounted) return;
    if (!widget.modal) {
      if (failed || _cleanupFailed) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
            content: Text(_t(
                context,
                'The Mac did not confirm cleanup. Check Downloads/Moze on the Mac.',
                'Mac 未确认已清理传输，请检查 Mac 上的「下载/Moze」。'))));
      }
      widget.onClose?.call();
      return;
    }
    Navigator.of(context)
        .pop(_UploadDialogResult(cleanupFailed: failed || _cleanupFailed));
  }

  String _size(int size) => size < 1024
      ? '$size B'
      : size < 1048576
          ? '${(size / 1024).toStringAsFixed(1)} KiB'
          : '${(size / 1048576).toStringAsFixed(1)} MiB';

  String _itemStatus(BuildContext context, _UploadItem item) {
    String t(String en, String zh) => _t(context, en, zh);
    switch (item.status) {
      case _ItemStatus.pending:
        return t('Waiting', '等待中');
      case _ItemStatus.uploading:
        return item.progressUnavailable
            ? t('Progress unavailable · still waiting for receipt',
                '进度不可用 · 仍在等待回执')
            : t('Uploading', '正在上传');
      case _ItemStatus.saved:
        return t('Saved on Mac', '已保存到 Mac');
      case _ItemStatus.failed:
      case _ItemStatus.unknown:
      case _ItemStatus.expired:
        return item.error ?? t('Failed', '失败');
      case _ItemStatus.unprocessed:
        return t('Not processed', '未处理');
      case _ItemStatus.cancelled:
        return t('Stopped', '已停止');
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.modal) return _buildEmbedded(context);
    String t(String en, String zh) => _t(context, en, zh);
    final count = _items.length;
    final saved = _items.where((i) => i.status == _ItemStatus.saved).length;
    final done = count > 0 && saved == count;
    final title = _busy
        ? (_cancelRequested ? t('Stopping…', '正在停止…') : t('Uploading', '正在上传'))
        : !_started
            ? t('Upload to Mac', '上传到 Mac')
            : _cancelRequested
                ? t('Stopped', '已停止')
                : done
                    ? t('Upload complete', '上传完成')
                    : saved > 0
                        ? t('Some files were not uploaded', '部分文件未上传')
                        : t('Upload interrupted', '上传中断');
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !_busy) unawaited(_close());
      },
      child: AlertDialog(
        scrollable: true,
        title: Text(title),
        content: SizedBox(
          width: 340,
          child: _buildDetails(context, embedded: false),
        ),
        actions: _buildActions(context),
      ),
    );
  }

  Widget _buildDetails(BuildContext context, {required bool embedded}) {
    String t(String en, String zh) => _t(context, en, zh);
    final count = _items.length;
    final saved = _items.where((i) => i.status == _ItemStatus.saved).length;
    final retryable = _items.where((i) => i.canRetry).length;
    final hasExpired = _items.any((i) => i.status == _ItemStatus.expired);
    final active =
        _activeIndex >= 0 && _activeIndex < count ? _items[_activeIndex] : null;
    final scheme = Theme.of(context).colorScheme;
    final rowHeight =
        (20 + MediaQuery.textScalerOf(context).scale(40)).clamp(0.0, 180.0);
    final maxListHeight = MediaQuery.sizeOf(context).height * .40;
    final listHeight =
        (rowHeight * (count < 1 ? 1 : count)).clamp(0.0, maxListHeight);
    final muted = embedded ? scheme.onSurfaceVariant : Colors.white70;
    final warning = embedded ? scheme.error : const Color(0xFFFFD28A);
    Widget itemRow(int i) {
      final item = _items[i];
      final isSaved = item.status == _ItemStatus.saved;
      final displayName =
          isSaved && item.savedName != null ? item.savedName! : item.name;
      final statusText = _itemStatus(context, item);
      return Padding(
        key: ValueKey('upload-item-$i'),
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (isSaved)
              Icon(
                Icons.check_circle_outline,
                size: 20,
                color: scheme.primary,
                semanticLabel: t('Saved', '已保存'),
              )
            else if (item.status == _ItemStatus.failed ||
                item.status == _ItemStatus.unknown ||
                item.status == _ItemStatus.expired)
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: Icon(
                  Icons.error_outline,
                  size: 20,
                  color: embedded ? scheme.error : const Color(0xFFFFB020),
                ),
              )
            else
              MozeFileGlyph(displayName),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  MozeFileNameLine(displayName),
                  MozeFileMetadata(
                    size: item.size != null ? _size(item.size!) : '—',
                    modified: item.modified,
                  ),
                  Text(
                    statusText,
                    key: ValueKey('upload-status-$i'),
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      color: isSaved ? muted : warning,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(widget.label, maxLines: 1, overflow: TextOverflow.ellipsis),
        Text(t('Downloads/Moze · $saved of $count saved',
            '下载/Moze · 已保存 $saved/$count')),
        const SizedBox(height: 8),
        if (embedded)
          ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: (listHeight * .7).clamp(40.0, 180.0),
            ),
            child: ListView.builder(
              shrinkWrap: true,
              primary: false,
              itemCount: count,
              itemBuilder: (_, i) => itemRow(i),
            ),
          )
        else
          SizedBox(
            height: listHeight,
            child: ListView.builder(
              primary: false,
              itemCount: count,
              itemBuilder: (_, i) => itemRow(i),
            ),
          ),
        if (_busy &&
            active != null &&
            active.status == _ItemStatus.uploading) ...[
          const SizedBox(height: 6),
          Text(
            '${active.name} · ${_size(active.bytes)}'
            '${active.size == null ? '' : ' / ${_size(active.size!)}'}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          LinearProgressIndicator(
            value: active.size == null ||
                    active.size! <= 0 ||
                    active.progressUnavailable
                ? null
                : (active.bytes / active.size!).clamp(0.0, 1.0),
          ),
          if (_progressAnomaly)
            Text(
              t('Progress readings look wrong; the saved receipt decides.',
                  '进度读数异常，以保存回执为准。'),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
        ],
        if (_error != null)
          Text(_error!, maxLines: 4, overflow: TextOverflow.ellipsis),
        if (_cleanupFailed)
          Text(
            t('Cleanup was not confirmed on the Mac. Check Downloads/Moze.',
                'Mac 未确认已清理，请检查「下载/Moze」。'),
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            key: const ValueKey('upload-cleanup-note'),
          ),
        if (!_busy && !_started)
          Text(t('Same names get a number. Up to 1 GiB per file.',
              '同名自动编号，单个文件上限 1 GiB。')),
        if (!_busy && _started && hasExpired && retryable == 0)
          Text(
            t('Expired items need picking the files again.', '已过期的文件需要重新选择。'),
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
          ),
      ],
    );
  }

  Future<void> _openHistory(BuildContext context) async {
    await showMozeHandoffHistory(
      context,
      deviceId: widget.id,
      deviceLabel: widget.label,
      onReupload: (pending) async {
        if (widget.onReupload != null) {
          await widget.onReupload!(pending.id);
          return;
        }
        await pickDesktopFiles(
          context,
          pending.deviceId,
          pending.deviceLabel,
          resumePendingId: pending.id,
        );
      },
    );
  }

  List<Widget> _buildActions(BuildContext context) {
    String t(String en, String zh) => _t(context, en, zh);
    final retryable = _items.where((i) => i.canRetry).length;
    final count = _items.length;
    return [
      if (!_busy)
        TextButton(
          key: const ValueKey('upload-history'),
          onPressed: () => unawaited(_openHistory(context)),
          child: Text(t('History', '交接记录')),
        ),
      if (!_busy && !_started)
        TextButton(
          onPressed: () {
            if (widget.modal) {
              Navigator.of(context)
                  .pop(const _UploadDialogResult(cleanupFailed: false));
            } else {
              unawaited(_close());
            }
          },
          child: Text(t('Cancel', '取消')),
        ),
      if (!_busy && _started)
        TextButton(
          key: const ValueKey('done-mac-upload'),
          onPressed: () => unawaited(_close()),
          child: Text(t('Done', '完成')),
        ),
      if (!_busy && _started && retryable > 0)
        FilledButton(
          key: const ValueKey('retry-mac-upload'),
          onPressed: _start,
          child: Text(t('Retry failed ($retryable)', '重试失败项 ($retryable)')),
        ),
      if (_busy && widget.modal)
        TextButton(
          key: const ValueKey('stop-mac-upload'),
          onPressed: _requestCancel,
          child: Text(
              _cancelRequested ? t('Stopping…', '正在停止…') : t('Stop', '停止')),
        ),
      if (!_busy && !_started)
        FilledButton(
          key: const ValueKey('confirm-mac-upload'),
          onPressed: _start,
          child: Text(t('Upload ($count)', '上传 $count 个文件')),
        ),
    ];
  }

  Widget _buildEmbedded(BuildContext context) {
    String t(String en, String zh) => _t(context, en, zh);
    final count = _items.length;
    final saved = _items.where((i) => i.status == _ItemStatus.saved).length;
    final done = count > 0 && saved == count;
    final retryable = _items.where((i) => i.canRetry).length;
    final active =
        _activeIndex >= 0 && _activeIndex < count ? _items[_activeIndex] : null;
    final title = _busy
        ? (_cancelRequested ? t('Stopping…', '正在停止…') : t('Uploading', '正在上传'))
        : !_started
            ? t('Upload to Mac', '上传到 Mac')
            : _cancelRequested
                ? t('Stopped', '已停止')
                : done
                    ? t('Upload complete', '上传完成')
                    : saved > 0
                        ? t('Some files were not uploaded', '部分文件未上传')
                        : t('Upload interrupted', '上传中断');
    final scheme = Theme.of(context).colorScheme;
    final summary = _busy && active != null
        ? '${active.name} · ${_size(active.bytes)}'
            '${active.size == null ? '' : ' / ${_size(active.size!)}'}'
        : t('Downloads/Moze · $saved of $count saved',
            '下载/Moze · 已保存 $saved/$count');
    final progress = _busy && active != null
        ? active.progressUnavailable
            ? null
            : active.size != null && active.size! > 0
                ? (active.bytes / active.size!).clamp(0.0, 1.0)
                : null
        : null;
    final header = Row(
      children: [
        if (_busy)
          const SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        else if (done)
          Icon(Icons.check_circle_outline, size: 20, color: scheme.primary)
        else
          Icon(
            retryable > 0 || _started ? Icons.error_outline : Icons.upload_file,
            size: 20,
            color: retryable > 0 || _started ? scheme.error : scheme.primary,
          ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context)
                    .textTheme
                    .bodyMedium
                    ?.copyWith(fontWeight: FontWeight.w600),
              ),
              if (widget.collapsed || _busy)
                Text(
                  summary,
                  key: const ValueKey('remote-upload-summary'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context)
                      .textTheme
                      .bodySmall
                      ?.copyWith(color: scheme.onSurfaceVariant),
                ),
            ],
          ),
        ),
        if (_busy)
          TextButton(
            key: const ValueKey('stop-mac-upload'),
            onPressed: _requestCancel,
            child: Text(
              _cancelRequested ? t('Stopping…', '正在停止…') : t('Stop', '停止'),
            ),
          ),
        IconButton(
          key: const ValueKey('remote-upload-toggle'),
          focusNode: _toggleFocus,
          tooltip: widget.collapsed
              ? t('Expand transfer', '展开传输')
              : t('Collapse transfer', '收起传输'),
          constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
          onPressed: widget.onToggleCollapsed == null ? null : _toggleCollapsed,
          icon: Icon(widget.collapsed
              ? Icons.expand_more_rounded
              : Icons.expand_less_rounded),
        ),
      ],
    );
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !_busy) unawaited(_close());
      },
      child: Focus(
        focusNode: _panelFocus,
        canRequestFocus: !widget.collapsed,
        onKeyEvent: (node, event) {
          if (!widget.collapsed &&
              event is KeyDownEvent &&
              event.logicalKey == LogicalKeyboardKey.escape) {
            _toggleCollapsed();
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: Listener(
          behavior: HitTestBehavior.opaque,
          child: MozeV070IslandSurface(
            key: const ValueKey('remote-upload-island-surface'),
            padding: const EdgeInsets.fromLTRB(12, 6, 6, 10),
            tone: retryable > 0 && !_busy && _started
                ? MozeV070IslandTone.error
                : MozeV070IslandTone.normal,
            emphasis: _busy,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                header,
                if (progress != null)
                  Padding(
                    padding: const EdgeInsets.only(right: 6, top: 2, bottom: 4),
                    child: LinearProgressIndicator(value: progress),
                  ),
                if (!widget.collapsed) ...[
                  const SizedBox(height: 4),
                  _buildDetails(context, embedded: true),
                  const SizedBox(height: 6),
                  Align(
                    alignment: Alignment.centerRight,
                    child: Wrap(
                      spacing: 4,
                      runSpacing: 4,
                      alignment: WrapAlignment.end,
                      children: _buildActions(context),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
