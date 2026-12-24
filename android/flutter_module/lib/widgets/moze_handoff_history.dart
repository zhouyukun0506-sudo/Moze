import 'dart:async';

import 'package:fl_clash/ui/shape.dart';
import 'package:material_ui/material_ui.dart';

import '../app_icon.dart';
import '../core/moze_bridge.dart';
import '../design_system/moze_style.dart';
import '../device_contact.dart';
import '../handoff_history.dart';
import '../open_failure_diagnostics.dart';
import 'mobile_file_line.dart';
import 'moze_connection_preflight.dart';
import 'moze_product_motion.dart';
import '../core/moze_diagnostics_log.dart';

String _sizeText(int n) => n < 1024
    ? '$n B'
    : n < 1048576
        ? '${(n / 1024).toStringAsFixed(1)} KiB'
        : '${(n / 1048576).toStringAsFixed(1)} MiB';

String _timeText(int ms) {
  final at = DateTime.fromMillisecondsSinceEpoch(ms).toLocal();
  String two(int value) => value.toString().padLeft(2, '0');
  return '${at.year}-${two(at.month)}-${two(at.day)} ${two(at.hour)}:${two(at.minute)}';
}

String _workspaceLabel(String scope, bool zh) {
  if (scope == 'local') return zh ? '本机工作区' : 'This device';
  if (scope.startsWith('mac:')) return 'Mac · ${scope.substring(4)}';
  return scope;
}

/// Entry button used by existing transfer surfaces. [deviceId] narrows the
/// initial history filter to the device the transfer belongs to.
class MozeHandoffHistoryButton extends StatelessWidget {
  const MozeHandoffHistoryButton({
    super.key,
    this.deviceId,
    this.deviceLabel,
    this.workspace,
    this.iconOnly = false,
    this.ledger,
    this.files,
    this.resumer,
    this.onReupload,
  });

  final String? deviceId;
  final String? deviceLabel;
  final String? workspace;
  final bool iconOnly;
  final MozeHandoffLedger? ledger;
  final MozeHandoffFileService? files;
  final MozeHandoffResumer? resumer;
  final Future<void> Function(MozePendingHandoff pending)? onReupload;

  void _open(BuildContext context) {
    unawaited(showMozeHandoffHistory(
      context,
      deviceId: deviceId,
      deviceLabel: deviceLabel,
      workspace: workspace,
      ledger: ledger,
      files: files,
      resumer: resumer,
      onReupload: onReupload,
    ));
  }

  @override
  Widget build(BuildContext context) {
    if (iconOnly) {
      return IconButton(
        tooltip: mozeT(context, 'File handoff history', '文件交接记录'),
        onPressed: () => _open(context),
        icon: const AppIcon(Icons.history_rounded, size: 20),
      );
    }
    return TextButton.icon(
      onPressed: () => _open(context),
      icon: const AppIcon(Icons.history_rounded, size: 19),
      label: Text(mozeT(context, 'History', '交接记录')),
    );
  }
}

Future<void> showMozeHandoffHistory(
  BuildContext context, {
  String? deviceId,
  String? deviceLabel,
  String? workspace,
  MozeHandoffLedger? ledger,
  MozeHandoffFileService? files,
  MozeHandoffResumer? resumer,
  Future<void> Function(MozePendingHandoff pending)? onReupload,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    sheetAnimationStyle: MozeMotion.sheetStyle(context),
    builder: (sheetContext) => SizedBox(
      height: MediaQuery.sizeOf(sheetContext).height * 0.86,
      child: MozeHandoffHistoryPanel(
        initialDeviceId: deviceId,
        initialDeviceLabel: deviceLabel,
        initialWorkspace: workspace,
        ledger: ledger,
        files: files,
        resumer: resumer,
        onReupload: onReupload,
      ),
    ),
  );
}

/// Recent file handoffs separated by device and workspace. Metadata only:
/// clearing a record or a device never deletes files on either device.

/// Compact entry for the most recent verifiable handoff in the current
/// workspace. It is derived from [MozeHandoffLedger] on every build/listener
/// event; no second index is kept. When the workspace has no usable record
/// (or records are cleared/expired), the widget renders nothing.
class MozeRecentHandoffShortcut extends StatefulWidget {
  const MozeRecentHandoffShortcut({
    super.key,
    required this.workspace,
    this.ledger,
    this.files,
    this.onOpenTask,
    this.onOpenDevice,
  });

  final String workspace;
  final MozeHandoffLedger? ledger;
  final MozeHandoffFileService? files;
  final Future<void> Function(MozeHandoffRecord record)? onOpenTask;
  final Future<void> Function(MozeHandoffRecord record)? onOpenDevice;

  @override
  State<MozeRecentHandoffShortcut> createState() =>
      _MozeRecentHandoffShortcutState();
}

class _MozeRecentHandoffShortcutState
    extends State<MozeRecentHandoffShortcut> {
  late MozeHandoffLedger _ledger;
  late MozeHandoffFileService _files;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _bind();
    unawaited(_ledger.ensureLoaded());
  }

  void _bind() {
    _ledger = widget.ledger ?? MozeHandoffLedger.instance;
    _files = widget.files ?? MozeHandoffFileService();
    _ledger.addListener(_changed);
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void didUpdateWidget(MozeRecentHandoffShortcut oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.ledger != widget.ledger) {
      _ledger.removeListener(_changed);
      if (widget.ledger == null) {
        _ledger = MozeHandoffLedger.instance;
      } else {
        _ledger = widget.ledger!;
      }
      _ledger.addListener(_changed);
      unawaited(_ledger.ensureLoaded());
    }
    if (oldWidget.files != widget.files) {
      _files = widget.files ?? MozeHandoffFileService();
    }
  }

  @override
  void dispose() {
    _ledger.removeListener(_changed);
    super.dispose();
  }

  Future<void> _locate(MozeHandoffRecord record, bool zh) async {
    if (_busy) return;
    setState(() => _busy = true);
    MozeHandoffFileResult? result;
    try {
      result = await _files.openOrLocate(record,
          action: MozeHandoffFileAction.locate);
      if (result.success) {
        await _ledger.markRecordVerified(record.id);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (!mounted || result == null) return;
    ScaffoldMessenger.maybeOf(context)
        ?.showSnackBar(SnackBar(content: Text(result.message(zh))));
  }

  Future<void> _openDevice(MozeHandoffRecord record) async {
    final hook = widget.onOpenDevice;
    if (hook != null) {
      await hook(record);
      return;
    }
    if (!mounted) return;
    await showMozeHandoffHistory(
      context,
      deviceId: record.deviceId,
      deviceLabel: record.deviceLabel,
      workspace: record.workspace,
      ledger: _ledger,
      files: _files,
    );
  }

  @override
  Widget build(BuildContext context) {
    final zh = Localizations.localeOf(context).languageCode
        .toLowerCase()
        .startsWith('zh');
    final record =
        _ledger.latestForWorkspace(widget.workspace, now: DateTime.now());
    if (record == null) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    final conflict = _ledger.hasDifferentContentPeer(record);
    final unverified = _ledger.hasUnverifiedPeers(record);
    return Padding(
      key: const ValueKey('recent-handoff-shortcut'),
      padding: const EdgeInsets.fromLTRB(0, 4, 0, 4),
      child: Material(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(14),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 8, 6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(children: [
                const AppIcon(Icons.swap_horiz_rounded, size: 18),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    zh ? '最近交接' : 'Recent handoff',
                    style: Theme.of(context).textTheme.labelLarge,
                  ),
                ),
                TextButton(
                  key: const ValueKey('recent-handoff-all'),
                  onPressed: () => unawaited(_openDevice(record)),
                  child: Text(zh ? '全部记录' : 'All records'),
                ),
              ]),
              Text(
                record.savedName,
                key: const ValueKey('recent-handoff-name'),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.titleSmall,
              ),
              const SizedBox(height: 2),
              Text(
                '${record.deviceLabel} · ${record.direction.label(zh)} · ${_sizeText(record.size)} · ${_timeText(record.atMs)}',
                style: MozeStyle.metadata(context),
              ),
              if (conflict || unverified)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    conflict
                        ? (zh
                            ? '同名不同内容：已保留独立记录；打开或显示前请先核对。'
                            : 'Same name, different content: kept as separate records. Verify before opening or showing.')
                        : (zh
                            ? '同名记录的内容尚未确认一致；名称相同不代表同一文件。'
                            : 'A same-name record has not been verified as identical; equal names do not prove equal files.'),
                    key: const ValueKey('recent-handoff-same-name-warning'),
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: conflict ? scheme.error : scheme.onSurfaceVariant),
                  ),
                ),
              Wrap(spacing: 2, children: [
                TextButton.icon(
                  key: const ValueKey('recent-handoff-locate'),
                  onPressed: _busy ? null : () => unawaited(_locate(record, zh)),
                  icon: const AppIcon(Icons.my_location_outlined, size: 17),
                  label: Text(zh ? '显示文件位置' : 'Show file location'),
                ),
                TextButton.icon(
                  key: const ValueKey('recent-handoff-device'),
                  onPressed: () => unawaited(_openDevice(record)),
                  icon: const AppIcon(Icons.devices_other, size: 17),
                  label: Text(zh ? '所在设备' : 'Device records'),
                ),
                if (record.artifactRef != null && widget.onOpenTask != null)
                  TextButton.icon(
                    key: const ValueKey('recent-handoff-task'),
                    onPressed: () =>
                        unawaited(widget.onOpenTask!(record)),
                    icon: const AppIcon(Icons.task_alt, size: 17),
                    label: Text(zh ? '原任务' : 'Original task'),
                  ),
              ]),
            ],
          ),
        ),
      ),
    );
  }
}

class MozeHandoffHistoryPanel extends StatefulWidget {
  const MozeHandoffHistoryPanel({
    super.key,
    this.initialDeviceId,
    this.initialDeviceLabel,
    this.initialWorkspace,
    this.ledger,
    this.files,
    this.resumer,
    this.onReupload,
  });

  final String? initialDeviceId;
  final String? initialDeviceLabel;
  final String? initialWorkspace;
  final MozeHandoffLedger? ledger;
  final MozeHandoffFileService? files;
  final MozeHandoffResumer? resumer;
  final Future<void> Function(MozePendingHandoff pending)? onReupload;

  @override
  State<MozeHandoffHistoryPanel> createState() => _MozeHandoffHistoryPanelState();
}

class _MozeHandoffHistoryPanelState extends State<MozeHandoffHistoryPanel> {
  late MozeHandoffLedger _ledger;
  late MozeHandoffFileService _files;
  late MozeHandoffResumer _resumer;
  String? _deviceFilter;
  String? _workspaceFilter;
  String? _notice;
  bool _loading = true;
  bool _busy = false;
  String? _busyId;
  final Map<String, MozeResumeOutcomeStatus> _verifyStatuses = {};

  @override
  void initState() {
    super.initState();
    _ledger = widget.ledger ?? MozeHandoffLedger.instance;
    _files = widget.files ?? MozeHandoffFileService();
    _resumer = widget.resumer ?? MozeHandoffResumer(ledger: _ledger);
    _deviceFilter = widget.initialDeviceId;
    _workspaceFilter = widget.initialWorkspace;
    _ledger.addListener(_onLedger);
    unawaited(_load());
  }

  Future<void> _load() async {
    await _ledger.ensureLoaded();
    if (mounted) setState(() => _loading = false);
  }

  void _onLedger() {
    if (mounted) setState(() {});
  }

  @override
  void didUpdateWidget(MozeHandoffHistoryPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.ledger != widget.ledger) {
      _ledger.removeListener(_onLedger);
      _ledger = widget.ledger ?? MozeHandoffLedger.instance;
      _ledger.addListener(_onLedger);
      _resumer = widget.resumer ?? MozeHandoffResumer(ledger: _ledger);
    } else if (oldWidget.resumer != widget.resumer) {
      _resumer = widget.resumer ?? MozeHandoffResumer(ledger: _ledger);
    }
    if (oldWidget.files != widget.files) {
      _files = widget.files ?? MozeHandoffFileService();
    }
    unawaited(_load());
  }

  @override
  void dispose() {
    _ledger.removeListener(_onLedger);
    super.dispose();
  }

  bool get _zh => Localizations.localeOf(context)
      .languageCode
      .toLowerCase()
      .startsWith('zh');

  String _t(String en, String zh) => mozeT(context, en, zh);

  void _setNotice(String message) {
    if (mounted) setState(() => _notice = message);
  }

  Future<void> _actOnRecord(
      MozeHandoffRecord record, MozeHandoffFileAction action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _busyId = record.id;
      _notice = null;
    });
    try {
      final result = await _files.openOrLocate(record, action: action);
      if (result.success) {
        try {
          await _ledger.markRecordVerified(record.id);
        } catch (e, st) {
          // Marking the last verified time is metadata only.
          mozeLog.warn('moze_handoff_history', 'caught exception in moze_handoff_history.markRecordVerified', e, st);
        }
      }
      _setNotice(result.message(_zh));
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _busyId = null;
        });
      }
    }
  }

  void _traceVerifyOutcome(
      MozePendingHandoff pending, MozeResumeOutcome outcome) {
    final trace = MozeOpenTrace.instance;
    trace.begin(MozeOpenSource.fileAction);
    trace.skip(MozeOpenStage.notification);
    trace.skip(MozeOpenStage.workspace);
    trace.skip(MozeOpenStage.authorization);
    trace.skip(MozeOpenStage.history);
    switch (outcome.status) {
      case MozeResumeOutcomeStatus.confirmed:
        trace.complete(MozeOpenStage.fileVerify);
        MozeDeviceContactTrace.instance
            .markFileVerified(pending.deviceId, DateTime.now());
      case MozeResumeOutcomeStatus.notFound:
        trace.fail(MozeOpenStage.fileVerify, MozeOpenIssue.fileNotFound);
      case MozeResumeOutcomeStatus.needsReselect:
        trace.fail(MozeOpenStage.fileVerify, MozeOpenIssue.filePermission);
      case MozeResumeOutcomeStatus.identityMismatch:
        trace.fail(MozeOpenStage.fileVerify, MozeOpenIssue.fileMismatch);
      case MozeResumeOutcomeStatus.unsupported:
        trace.fail(MozeOpenStage.fileVerify, MozeOpenIssue.fileUnsupported);
      case MozeResumeOutcomeStatus.offline:
        trace.fail(MozeOpenStage.fileVerify, MozeOpenIssue.fileOffline);
      case MozeResumeOutcomeStatus.unpaired:
      case MozeResumeOutcomeStatus.revoked:
        trace.fail(MozeOpenStage.fileVerify, MozeOpenIssue.filePermission);
      case MozeResumeOutcomeStatus.unableToVerify:
      case MozeResumeOutcomeStatus.missingRecord:
        trace.fail(MozeOpenStage.fileVerify, MozeOpenIssue.fileMappingMissing);
      case MozeResumeOutcomeStatus.processing:
      case MozeResumeOutcomeStatus.busy:
        trace.mark(MozeOpenStage.fileVerify, MozeOpenStageOutcome.inProgress);
      case MozeResumeOutcomeStatus.failed:
        trace.fail(MozeOpenStage.fileVerify, MozeOpenIssue.fileVerifyTimeout);
      case MozeResumeOutcomeStatus.workspaceChanged:
        trace.fail(MozeOpenStage.fileVerify, MozeOpenIssue.unknown);
    }
    trace.finish();
  }

  Future<void> _verifyPending(MozePendingHandoff pending) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _busyId = pending.id;
      _notice = null;
    });
    try {
      final outcome = await _resumer.verifyPending(pending.id, attempts: 3);
      _traceVerifyOutcome(pending, outcome);
      _verifyStatuses[pending.id] = outcome.status;
      _setNotice(outcome.message(_zh));
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _busyId = null;
        });
      }
    }
  }

  Future<void> _reuploadPending(MozePendingHandoff pending) async {
    if (_busy) return;
    final capabilities = _resumer.capabilitiesFor(pending.direction);
    String fallbackGuidance() => pending.direction == MozeHandoffDirection.macToPhone
        ? _t(
            'Open the Mac conversation and choose this file to save it again.',
            '请回到 Mac 会话重新选择该文件保存。',
          )
        : _t(
            'Choose this file again from the transfer entry.',
            '请回到传输入口重新选择该文件。',
          );
    // Always verify the original transfer id before offering to upload again,
    // so a file that was already saved is recorded instead of duplicated.
    if (capabilities.verifyById) {
      setState(() {
        _busy = true;
        _busyId = pending.id;
        _notice = null;
      });
      late final MozeResumeOutcome outcome;
      try {
        outcome = await _resumer.verifyPending(pending.id, attempts: 3);
        _traceVerifyOutcome(pending, outcome);
      } finally {
        if (mounted) {
          setState(() {
            _busy = false;
            _busyId = null;
          });
        }
      }
      if (!mounted) return;
      switch (outcome.status) {
        case MozeResumeOutcomeStatus.confirmed:
          _setNotice(outcome.message(_zh));
          return;
        case MozeResumeOutcomeStatus.offline:
        case MozeResumeOutcomeStatus.unpaired:
        case MozeResumeOutcomeStatus.revoked:
        case MozeResumeOutcomeStatus.busy:
        case MozeResumeOutcomeStatus.processing:
        case MozeResumeOutcomeStatus.workspaceChanged:
          _setNotice(outcome.message(_zh));
          return;
        case MozeResumeOutcomeStatus.notFound:
        case MozeResumeOutcomeStatus.needsReselect:
        case MozeResumeOutcomeStatus.identityMismatch:
        case MozeResumeOutcomeStatus.unsupported:
        case MozeResumeOutcomeStatus.unableToVerify:
        case MozeResumeOutcomeStatus.failed:
        case MozeResumeOutcomeStatus.missingRecord:
          break;
      }
      final callback = widget.onReupload;
      if (callback != null) {
        await callback(pending);
      } else {
        _setNotice(
            outcome.status == MozeResumeOutcomeStatus.notFound ||
                    outcome.status == MozeResumeOutcomeStatus.needsReselect ||
                    outcome.status == MozeResumeOutcomeStatus.identityMismatch ||
                    outcome.status == MozeResumeOutcomeStatus.unsupported
                ? outcome.message(_zh)
                : fallbackGuidance());
      }
      return;
    }
    final callback = widget.onReupload;
    if (callback != null) {
      await callback(pending);
      return;
    }
    _setNotice(fallbackGuidance());
  }

  Future<void> _removeRecord(MozeHandoffRecord record) async {
    if (_busy) return;
    final remove = await showDialog<bool>(
      context: context,
      animationStyle: MozeMotion.style(context),
      builder: (ctx) {
        final zh = Localizations.localeOf(ctx)
            .languageCode
            .toLowerCase()
            .startsWith('zh');
        return AlertDialog(
          scrollable: true,
          title: Text(zh ? '移除此记录？' : 'Remove this record?'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(record.savedName),
              const SizedBox(height: 6),
              Text(
                zh
                    ? '仅从本机移除此记录，不会删除已保存的文件。'
                    : 'Removes this record from this phone only. The saved file is not deleted.',
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: Text(zh ? '取消' : 'Cancel'),
            ),
            FilledButton(
              key: const ValueKey('confirm-remove-record'),
              onPressed: () => Navigator.of(ctx).pop(true),
              child: Text(zh ? '移除' : 'Remove'),
            ),
          ],
        );
      },
    );
    if (remove != true || !mounted) return;
    await _ledger.clearRecord(record.id);
    _setNotice(_t(
        'Record removed. The file was not deleted.', '已移除记录，文件未被删除。'));
  }

  Future<void> _removePending(MozePendingHandoff pending) async {
    if (_busy) return;
    final remove = await showDialog<bool>(
      context: context,
      animationStyle: MozeMotion.style(context),
      builder: (ctx) {
        final zh = Localizations.localeOf(ctx)
            .languageCode
            .toLowerCase()
            .startsWith('zh');
        return AlertDialog(
          scrollable: true,
          title: Text(zh ? '移除未完成传输记录？' : 'Remove unfinished transfer record?'),
          content: Text(
            zh
                ? '仅移除此本机记录，不会删除任何文件，也不会取消其他正在进行的传输。'
                : 'Only removes this local record. No file is deleted and other active transfers are not affected.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: Text(zh ? '取消' : 'Cancel'),
            ),
            FilledButton(
              key: const ValueKey('confirm-remove-pending'),
              onPressed: () => Navigator.of(ctx).pop(true),
              child: Text(zh ? '移除' : 'Remove'),
            ),
          ],
        );
      },
    );
    if (remove != true || !mounted) return;
    await _ledger.removePending(pending.id);
    _setNotice(_t('Unfinished transfer record removed. No file was deleted.',
        '已移除未完成传输记录，未删除任何文件。'));
  }

  Future<void> _openClearDialog() async {
    if (_busy) return;
    final records = _ledger.records;
    if (records.isEmpty) return;
    final counts = <String, ({String label, int count})>{};
    for (final record in records) {
      final old = counts[record.deviceId];
      counts[record.deviceId] = (
        label: record.deviceLabel,
        count: (old?.count ?? 0) + 1,
      );
    }
    final deviceIds = counts.keys.toList()..sort();
    final total = records.length;
    final current = _deviceFilter;
    var selected = current != null && counts.containsKey(current)
        ? current
        : deviceIds.length == 1
            ? deviceIds.first
            : '*';
    final choice = await showDialog<String>(
      context: context,
      animationStyle: MozeMotion.style(context),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final zh = Localizations.localeOf(ctx)
              .languageCode
              .toLowerCase()
              .startsWith('zh');
          final scopeCount =
              selected == '*' ? total : (counts[selected]?.count ?? 0);
          final scopeLabel = selected == '*'
              ? (zh ? '全部设备' : 'All devices')
              : (counts[selected]?.label ?? selected);
          return AlertDialog(
            scrollable: true,
            title: Text(zh ? '清理交接记录？' : 'Clear handoff records?'),
            content: SizedBox(
              width: 360,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    zh ? '选择清理范围' : 'Choose what to clear',
                    style: Theme.of(ctx).textTheme.labelLarge,
                  ),
                  const SizedBox(height: 4),
                  for (final id in deviceIds)
                    ListTile(
                      key: ValueKey('clear-scope-$id'),
                      shape: AppShape.md,
                      contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                      selected: selected == id,
                      title: Text('${counts[id]!.label} · ${counts[id]!.count}'),
                      subtitle: Text(id),
                      trailing: selected == id
                          ? AppIcon(Icons.check_circle,
                              color: Theme.of(ctx).colorScheme.primary)
                          : null,
                      onTap: () => setDialogState(() => selected = id),
                    ),
                  if (deviceIds.length > 1)
                    ListTile(
                      key: const ValueKey('clear-scope-all'),
                      shape: AppShape.md,
                      contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                      selected: selected == '*',
                      title: Text(zh ? '全部设备 · $total' : 'All devices · $total'),
                      trailing: selected == '*'
                          ? AppIcon(Icons.check_circle,
                              color: Theme.of(ctx).colorScheme.primary)
                          : null,
                      onTap: () => setDialogState(() => selected = '*'),
                    ),
                  const SizedBox(height: 8),
                  Text(
                    zh
                        ? '将从本机移除 $scopeCount 条记录（$scopeLabel）。手机和 Mac 上的文件都不会被删除。未完成传输单独保留，请在传输入口处理。'
                        : 'Removes $scopeCount local records ($scopeLabel) from this phone. Files on this phone and on the Mac are not deleted. Unfinished transfers are kept separately and handled from the transfer entry.',
                    style: Theme.of(ctx).textTheme.bodySmall,
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: Text(zh ? '取消' : 'Cancel'),
              ),
              FilledButton(
                key: const ValueKey('confirm-clear-history'),
                onPressed: () => Navigator.of(ctx).pop(selected),
                child: Text(zh
                    ? '清理 $scopeCount 条记录'
                    : 'Clear $scopeCount records'),
              ),
            ],
          );
        },
      ),
    );
    if (choice == null || !mounted) return;
    final removed = choice == '*'
        ? await _ledger.clearAll()
        : await _ledger.clearForDevice(choice);
    if (!mounted) return;
    setState(() {
      if (choice != '*' && _deviceFilter == choice) _deviceFilter = null;
      _notice = _t(
        'Cleared $removed local records. Files were not deleted.',
        '已清理 $removed 条本机记录，文件未被删除。',
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final zh = _zh;
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final devices = _ledger.deviceFacets(workspace: _workspaceFilter);
    final workspaces = _ledger.workspaceFacets(deviceId: _deviceFilter);
    final effectiveDevice = _deviceFilter != null &&
            devices.any((facet) => facet.id == _deviceFilter)
        ? _deviceFilter
        : null;
    final effectiveWorkspace = _workspaceFilter != null &&
            workspaces.any((facet) => facet.scope == _workspaceFilter)
        ? _workspaceFilter
        : null;
    final records = _ledger.filtered(
        deviceId: effectiveDevice, workspace: effectiveWorkspace);
    final pending = _ledger.pendingFiltered(
        deviceId: effectiveDevice, workspace: effectiveWorkspace);
    final hasAny = _ledger.records.isNotEmpty || _ledger.pending.isNotEmpty;

    final groups = <String, List<MozeHandoffRecord>>{};
    for (final record in records) {
      groups
          .putIfAbsent('${record.deviceId}\u0000${record.workspace}', () => [])
          .add(record);
    }

    return SingleChildScrollView(
      padding: const EdgeInsets.only(bottom: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 8, 4),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    zh ? '文件交接记录' : 'File handoff history',
                    style: text.titleMedium,
                  ),
                ),
                IconButton(
                  tooltip: zh ? '关闭' : 'Close',
                  onPressed: () => Navigator.of(context).maybePop(),
                  icon: const AppIcon(Icons.close),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(
              zh
                  ? '记录仅保存在本机，并按设备和工作区区分。清理记录不会删除文件。'
                  : 'Records stay on this phone and are grouped by device and workspace. Clearing records never deletes files.',
              style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ),
          if (devices.length > 1 || workspaces.length > 1)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (devices.length > 1)
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        ChoiceChip(
                          label: Text(zh ? '全部设备' : 'All devices'),
                          selected: effectiveDevice == null,
                          onSelected: (_) => setState(() {
                            _deviceFilter = null;
                            _notice = null;
                          }),
                        ),
                        for (final facet in devices)
                          ChoiceChip(
                            key: ValueKey('handoff-device-${facet.id}'),
                            label: Text(facet.label),
                            selected: effectiveDevice == facet.id,
                            onSelected: (_) => setState(() {
                              _deviceFilter = facet.id;
                              _notice = null;
                            }),
                          ),
                      ],
                    ),
                  if (workspaces.length > 1) ...[
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        ChoiceChip(
                          label: Text(zh ? '全部工作区' : 'All workspaces'),
                          selected: effectiveWorkspace == null,
                          onSelected: (_) => setState(() {
                            _workspaceFilter = null;
                            _notice = null;
                          }),
                        ),
                        for (final facet in workspaces)
                          ChoiceChip(
                            key: ValueKey('handoff-workspace-${facet.scope}'),
                            label: Text(_workspaceLabel(facet.scope, zh)),
                            selected: effectiveWorkspace == facet.scope,
                            onSelected: (_) => setState(() {
                              _workspaceFilter = facet.scope;
                              _notice = null;
                            }),
                          ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
            child: Wrap(
              spacing: 8,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  zh
                      ? '共 ${_ledger.records.length} 条记录'
                      : '${_ledger.records.length} records',
                  style: text.labelMedium?.copyWith(
                      color: scheme.onSurfaceVariant),
                ),
                TextButton.icon(
                  key: const ValueKey('handoff-clear-history'),
                  onPressed: _busy || _ledger.records.isEmpty
                      ? null
                      : _openClearDialog,
                  icon: const AppIcon(Icons.delete_sweep_outlined, size: 18),
                  label: Text(zh ? '清理记录…' : 'Clear records…'),
                ),
              ],
            ),
          ),
          if (_notice != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 2, 16, 4),
              child: Semantics(
                liveRegion: true,
                child: DecoratedBox(
                  key: const ValueKey('handoff-notice'),
                  decoration: BoxDecoration(
                    color: scheme.secondaryContainer,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(8),
                    child: Text(
                      _notice!,
                      style: text.bodySmall
                          ?.copyWith(color: scheme.onSecondaryContainer),
                    ),
                  ),
                ),
              ),
            ),
          if (_loading)
            const Padding(
              padding: EdgeInsets.all(32),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (!hasAny)
            Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  AppIcon(Icons.swap_horiz_rounded,
                      size: 32, color: scheme.onSurfaceVariant),
                  const SizedBox(height: 8),
                  Text(
                    zh ? '还没有文件交接记录' : 'No file handoffs yet',
                    style: text.titleSmall,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    zh
                        ? '发送到 Mac 或从 Mac 保存的文件会出现在这里。'
                        : 'Files you send to a Mac or save from a Mac appear here.',
                    textAlign: TextAlign.center,
                    style: text.bodySmall
                        ?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                ],
              ),
            )
          else ...[
            if (pending.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 4),
                child: Text(
                  zh
                      ? '未完成传输 · 单独处理'
                      : 'Unfinished transfers · handled separately',
                  style: text.titleSmall,
                ),
              ),
            for (final row in pending)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: _pendingCard(context, row, zh),
              ),
            if (records.isEmpty && pending.isNotEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(
                    horizontal: 16, vertical: 12),
                child: Text(
                  zh ? '没有已保存的交接记录。' : 'No saved handoff records.',
                  style: text.bodySmall
                      ?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ),
            for (final group in groups.entries) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 2),
                child: Text(
                  '${group.value.first.deviceLabel} · ${_workspaceLabel(group.value.first.workspace, zh)}',
                  key: ValueKey('handoff-group-${group.key}'),
                  style: text.labelLarge,
                ),
              ),
              for (final record in group.value)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: _recordCard(context, record, zh),
                ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _recordCard(
      BuildContext context, MozeHandoffRecord record, bool zh) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final busy = _busyId == record.id;
    return Padding(
      key: ValueKey('handoff-record-${record.id}'),
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Material(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 10, 4, 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: MozeFileGlyph(record.savedName),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        MozeFileNameLine(record.savedName),
                        if (record.savedName != record.requestedName)
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Text(
                              zh
                                  ? '原名：${record.requestedName}'
                                  : 'Original: ${record.requestedName}',
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: text.bodySmall
                                  ?.copyWith(color: scheme.onSurfaceVariant),
                            ),
                          ),
                        const SizedBox(height: 4),
                        Wrap(
                          spacing: 8,
                          runSpacing: 2,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(record.direction.label(zh),
                                style: text.labelMedium),
                            Text(_timeText(record.atMs),
                                style: text.bodySmall
                                    ?.copyWith(color: scheme.onSurfaceVariant)),
                            Text(_sizeText(record.size),
                                style: text.bodySmall
                                    ?.copyWith(color: scheme.onSurfaceVariant)),
                            Text(
                              record.result.label(zh),
                              style: text.labelMedium
                                  ?.copyWith(color: scheme.primary),
                            ),
                          ],
                        ),
                        if (_ledger.sameNamePeers(record).isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Text(
                              _ledger.hasDifferentContentPeer(record)
                                  ? (zh
                                      ? '同名不同内容：同一保存位置存在另一个同名文件；名称不足以证明是同一份，请核对大小、来源与核对时间。'
                                      : 'Same name, different content: another file with this name exists in the same saved location. The name is not proof of identity; compare size, source and verification time.')
                                  : (zh
                                      ? '存在同名记录，但内容尚未确认一致；不会自动改写历史关联。'
                                      : 'A same-name record exists, but equal content is not verified; history links are not rewritten automatically.'),
                              key: ValueKey('handoff-same-name-${record.id}'),
                              style: text.bodySmall?.copyWith(
                                color: _ledger.hasDifferentContentPeer(record)
                                    ? scheme.error
                                    : scheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        if (record.artifactRef != null ||
                            record.sourceTask != null) ...[
                          const SizedBox(height: 4),
                          Wrap(
                            key: ValueKey('handoff-record-task-${record.id}'),
                            spacing: 8,
                            runSpacing: 2,
                            children: [
                              if (record.sourceTask != null)
                                Text(
                                  zh
                                      ? '来源任务：${record.sourceTask}'
                                      : 'Source task: ${record.sourceTask}',
                                  style: text.bodySmall,
                                ),
                              if (record.sourceDevice != null)
                                Text(
                                  zh
                                      ? '生成设备：${record.sourceDevice}'
                                      : 'From device: ${record.sourceDevice}',
                                  style: text.bodySmall,
                                ),
                              Text(
                                zh
                                    ? '最后核对：${_timeText(record.verifiedAtMs ?? record.atMs)}'
                                    : 'Last verified: ${_timeText(record.verifiedAtMs ?? record.atMs)}',
                                style: text.bodySmall,
                              ),
                              Text(
                                zh
                                    ? '保存端：${record.direction.targetLabel(zh)}'
                                    : 'Owning endpoint: ${record.direction.targetLabel(zh)}',
                                style: text.bodySmall,
                              ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
              Wrap(
                spacing: 2,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  TextButton.icon(
                    key: ValueKey('handoff-open-${record.id}'),
                    onPressed: _busy
                        ? null
                        : () => _actOnRecord(record, MozeHandoffFileAction.open),
                    icon: busy
                        ? const SizedBox.square(
                            dimension: 16,
                            child: CircularProgressIndicator(strokeWidth: 2))
                        : const AppIcon(Icons.open_in_new_rounded, size: 17),
                    label: Text(record.direction ==
                            MozeHandoffDirection.phoneToMac
                        ? (zh ? '在 Mac 上打开' : 'Open on Mac')
                        : (zh ? '在手机上打开' : 'Open on phone')),
                  ),
                  TextButton.icon(
                    key: ValueKey('handoff-locate-${record.id}'),
                    onPressed: _busy
                        ? null
                        : () => _actOnRecord(
                            record, MozeHandoffFileAction.locate),
                    icon: const AppIcon(Icons.my_location_outlined, size: 17),
                    label: Text(record.direction ==
                            MozeHandoffDirection.phoneToMac
                        ? (zh ? '在 Mac 上显示' : 'Show on Mac')
                        : (zh ? '在手机上查看' : 'View on phone')),
                  ),
                  IconButton(
                    key: ValueKey('handoff-remove-${record.id}'),
                    tooltip: zh ? '移除记录' : 'Remove record',
                    onPressed: _busy ? null : () => _removeRecord(record),
                    icon: const AppIcon(Icons.delete_outline, size: 19),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _pendingCard(
      BuildContext context, MozePendingHandoff pending, bool zh) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final busy = _busyId == pending.id;
    final needsReselect = pending.state == MozePendingState.needsReselect;
    final label = needsReselect
        ? (zh ? '重新选择文件' : 'Choose file again')
        : _resumer.reuploadLabel(pending.direction, zh);
    return Padding(
      key: ValueKey('handoff-pending-${pending.id}'),
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Material(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 10, 4, 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: MozeFileGlyph(pending.requestedName),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        MozeFileNameLine(pending.requestedName),
                        const SizedBox(height: 4),
                        Wrap(
                          spacing: 8,
                          runSpacing: 2,
                          children: [
                            Text(pending.direction.label(zh),
                                style: text.labelMedium),
                            Text(_timeText(pending.atMs),
                                style: text.bodySmall
                                    ?.copyWith(color: scheme.onSurfaceVariant)),
                            if (pending.size != null)
                              Text(_sizeText(pending.size!),
                                  style: text.bodySmall?.copyWith(
                                      color: scheme.onSurfaceVariant)),
                          ],
                        ),
                        const SizedBox(height: 2),
                        Text(
                          pending.state.label(zh),
                          style: text.labelMedium?.copyWith(
                            color: pending.state == MozePendingState.needsReselect
                                ? scheme.error
                                : scheme.tertiary,
                          ),
                        ),
                        Text(
                          _resumer.reuploadHint(pending.direction, zh),
                          style: text.bodySmall
                              ?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              Wrap(
                spacing: 2,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (!needsReselect)
                    TextButton(
                      key: ValueKey('handoff-check-${pending.id}'),
                      onPressed:
                          _busy ? null : () => _verifyPending(pending),
                      child: Text(zh ? '核实是否已保存' : 'Check saved status'),
                    ),
                  if (_verifyStatuses[pending.id] ==
                          MozeResumeOutcomeStatus.offline &&
                      pending.direction == MozeHandoffDirection.phoneToMac)
                    TextButton.icon(
                      key: ValueKey('handoff-check-connection-${pending.id}'),
                      onPressed: _busy
                          ? null
                          : () => unawaited(runMozeConnectionCheck(
                                context,
                                deviceId: pending.deviceId,
                                isStillCurrent: () => mounted,
                                onRecovered: () => _verifyPending(pending),
                              )),
                      icon: const AppIcon(Icons.network_check, size: 17),
                      label: Text(zh ? '检查连接' : 'Check connection'),
                    ),
                  TextButton.icon(
                    key: ValueKey('handoff-reupload-${pending.id}'),
                    onPressed: _busy
                        ? null
                        : () => _reuploadPending(pending),
                    icon: busy
                        ? const SizedBox.square(
                            dimension: 16,
                            child: CircularProgressIndicator(strokeWidth: 2))
                        : const AppIcon(Icons.refresh_rounded, size: 17),
                    label: Text(label),
                  ),
                  TextButton(
                    key: ValueKey('handoff-remove-pending-${pending.id}'),
                    onPressed: _busy ? null : () => _removePending(pending),
                    child: Text(zh ? '移除' : 'Remove'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
