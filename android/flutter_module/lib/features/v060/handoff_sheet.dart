import 'package:material_ui/material_ui.dart';

import '../../core/moze_bridge.dart';
import '../../moze_selectable_text.dart';
import '../../widgets/moze_product_components.dart';
import 'device_handoff.dart';

/// UI 9: In-place status chip showing peer handoff progress & read-only verify / revoke.
class MozeHandoffTriggerChip extends StatelessWidget {
  const MozeHandoffTriggerChip({
    super.key,
    required this.controller,
    required this.workspaceScope,
    required this.deviceId,
    required this.onOpenSheet,
  });

  final MozeContinuationController controller;
  final String workspaceScope;
  final String deviceId;
  final VoidCallback onOpenSheet;

  @override
  Widget build(BuildContext context) {
    final status = controller.lastStatus;
    if (status == MozeContinuationUiStatus.idle) {
      return IconButton(
        tooltip: mozeT(context, 'Continue on another device', '在另一台设备继续'),
        icon: const Icon(Icons.devices_rounded),
        onPressed: onOpenSheet,
      );
    }

    final peerName = controller.lastDeviceLabel ?? 'Mac';
    final (label, tone) = switch (status) {
      MozeContinuationUiStatus.sending =>
        (mozeT(context, 'Sending…', '发送中…'), MozeTone.active),
      MozeContinuationUiStatus.waitingPeer =>
        (mozeT(context, 'Waiting $peerName', '等 $peerName 接收'), MozeTone.active),
      MozeContinuationUiStatus.accepted =>
        (mozeT(context, 'Accepted', '已接收'), MozeTone.active),
      MozeContinuationUiStatus.later =>
        (mozeT(context, 'Deferred', '对方稍后看'), MozeTone.neutral),
      MozeContinuationUiStatus.rejected =>
        (mozeT(context, 'Declined', '对方暂不接收'), MozeTone.neutral),
      MozeContinuationUiStatus.revoked =>
        (mozeT(context, 'Revoked', '已撤回'), MozeTone.neutral),
      MozeContinuationUiStatus.needsVerify =>
        (mozeT(context, 'Needs check', '需要核对'), MozeTone.attention),
      MozeContinuationUiStatus.failed =>
        (mozeT(context, 'Failed', '交接失败'), MozeTone.error),
      MozeContinuationUiStatus.idle => ('', MozeTone.neutral),
    };

    final verifiedMs = controller.lastVerifiedAtMs;
    final verifiedTip = verifiedMs == null
        ? label
        : () {
            final dt = DateTime.fromMillisecondsSinceEpoch(verifiedMs);
            final hh = dt.hour.toString().padLeft(2, '0');
            final mm = dt.minute.toString().padLeft(2, '0');
            final ss = dt.second.toString().padLeft(2, '0');
            return mozeT(
              context,
              '$label · last confirmed $hh:$mm:$ss ($peerName)',
              '$label · 最后确认 $hh:$mm:$ss（$peerName）',
            );
          }();

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Tooltip(
          message: verifiedTip,
          child: ActionChip(
            avatar: const Icon(Icons.devices_rounded, size: 16),
            label: Text(label),
            onPressed: () {
            final handoffId = controller.lastHandoffId;
            if (handoffId == null) {
              onOpenSheet();
              return;
            }
            _showReceiptDetails(context, handoffId, peerName, label, tone);
          },
          ),
        ),
        if (controller.lastHandoffId != null &&
            (status == MozeContinuationUiStatus.waitingPeer ||
                status == MozeContinuationUiStatus.needsVerify))
          IconButton(
            tooltip: mozeT(context, 'Revoke handoff', '撤回交接'),
            icon: Icon(
              Icons.undo_rounded,
              size: 18,
              color: MozeStyle.color(context, tone),
            ),
            onPressed: () => controller.revoke(
              handoffId: controller.lastHandoffId!,
              deviceId: deviceId,
              workspaceScope: workspaceScope,
            ),
          ),
      ],
    );
  }

  void _showReceiptDetails(
    BuildContext context,
    String handoffId,
    String peerName,
    String statusLabel,
    MozeTone tone,
  ) {
    final rec = controller.items.cast<MozeContinuationHandoffRecord?>().firstWhere(
          (r) => r?.handoffId == handoffId,
          orElse: () => null,
        );
    String fmt(int? ms) {
      if (ms == null || ms <= 0) return mozeT(context, '—', '—');
      final dt = DateTime.fromMillisecondsSinceEpoch(ms);
      return '${dt.month}/${dt.day} ${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}:${dt.second.toString().padLeft(2, '0')}';
    }

    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetCtx) => Padding(
        padding: const EdgeInsets.fromLTRB(MozeStyle.gutter, 0, MozeStyle.gutter, MozeStyle.gutter),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            MozeSectionHeader(mozeT(sheetCtx, 'Handoff receipt', '接力回执详情')),
            const SizedBox(height: 8),
            ListTile(
              dense: true,
              title: Text(mozeT(sheetCtx, 'Status · Device', '状态 · 对端设备')),
              trailing: Text('$statusLabel · $peerName'),
            ),
            ListTile(
              dense: true,
              title: Text(mozeT(sheetCtx, 'Created', '创建时间')),
              trailing: Text(fmt(rec?.createdAtMs)),
            ),
            ListTile(
              dense: true,
              title: Text(mozeT(sheetCtx, 'Accepted', '接收时间')),
              trailing: Text(fmt(rec?.confirmedAtMs)),
            ),
            ListTile(
              dense: true,
              title: Text(mozeT(sheetCtx, 'Last verified', '最近核对')),
              trailing: Text(fmt(controller.lastVerifiedAtMs)),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              alignment: WrapAlignment.end,
              children: [
                OutlinedButton(
                  onPressed: () async {
                    Navigator.of(sheetCtx).pop();
                    await controller.verifyReadOnly(
                      handoffId: handoffId,
                      deviceId: deviceId,
                      workspaceScope: workspaceScope,
                    );
                  },
                  child: Text(mozeT(sheetCtx, 'Verify (read-only)', '只读核对')),
                ),
                FilledButton(
                  onPressed: () {
                    Navigator.of(sheetCtx).pop();
                    onOpenSheet();
                  },
                  child: Text(mozeT(sheetCtx, 'New handoff', '发起新接力')),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// F5: Opt-in sheet to hand off current conversation location / draft / doc copy / attachments.
class MozeContinueOnDeviceSheet extends StatefulWidget {
  const MozeContinueOnDeviceSheet({
    super.key,
    required this.controller,
    required this.deviceId,
    required this.deviceLabel,
    required this.workspaceScope,
    required this.hasSharedWorkspaceAccess,
    required this.location,
    this.availableDevices = const [],
    this.draftText,
    this.docCopy,
    this.attachments,
  });

  final MozeContinuationController controller;
  final String deviceId;
  final String deviceLabel;
  final String workspaceScope;
  final bool hasSharedWorkspaceAccess;
  final Map<String, Object?> location;
  final List<({String id, String label, bool hasSharedAccess})> availableDevices;
  final String? draftText;
  final Map<String, Object?>? docCopy;
  final List<Map<String, Object?>>? attachments;

  @override
  State<MozeContinueOnDeviceSheet> createState() =>
      _MozeContinueOnDeviceSheetState();
}

class _MozeContinueOnDeviceSheetState extends State<MozeContinueOnDeviceSheet> {
  late String _selectedDeviceId;
  late String _selectedDeviceLabel;
  late bool _selectedHasSharedAccess;
  bool _includeDraft = false;
  bool _includeDocCopy = false;
  bool _includeAttachments = false;
  bool _busy = false;
  String? _statusMsg;

  @override
  void initState() {
    super.initState();
    _selectedDeviceId = widget.deviceId;
    _selectedDeviceLabel = widget.deviceLabel;
    _selectedHasSharedAccess = widget.hasSharedWorkspaceAccess;
  }

  String _fmtBytes(int bytes) {
    if (bytes < 1024) return '${bytes}B';
    return '${(bytes / 1024).toStringAsFixed(1)}KB';
  }

  @override
  Widget build(BuildContext context) {
    final canShareDraftOrFiles = _selectedHasSharedAccess;
    final draftBytes = widget.draftText?.codeUnits.length ?? 0;
    final docBytes = (widget.docCopy?['markdown'] as String?)?.codeUnits.length ?? 0;
    final attBytes = (widget.attachments ?? const []).fold<int>(
      0,
      (sum, a) => sum + (a['size'] is num ? (a['size'] as num).toInt() : 0),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        MozeStyle.gutter,
        8,
        MozeStyle.gutter,
        MozeStyle.gutter,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            mozeT(
              context,
              'Continue on $_selectedDeviceLabel',
              '在 $_selectedDeviceLabel 上继续',
            ),
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 6),
          Text(
            mozeT(
              context,
              'Target workspace: ${widget.workspaceScope}. Only selected items are sent.',
              '目标工作区：${widget.workspaceScope}。仅发送你勾选的内容，对端确认后才接收。',
            ),
            style: MozeStyle.metadata(context),
          ),
          if (widget.availableDevices.length > 1) ...[
            const SizedBox(height: MozeStyle.gap),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                for (final dev in widget.availableDevices)
                  ChoiceChip(
                    label: Text(dev.label),
                    selected: dev.id == _selectedDeviceId,
                    onSelected: (_) => setState(() {
                      _selectedDeviceId = dev.id;
                      _selectedDeviceLabel = dev.label;
                      _selectedHasSharedAccess = dev.hasSharedAccess;
                      if (!dev.hasSharedAccess) {
                        _includeDraft = false;
                        _includeAttachments = false;
                      }
                    }),
                  ),
              ],
            ),
          ],
          const SizedBox(height: MozeStyle.gap),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(mozeT(context, 'Current thread & scroll position', '当前会话位置（默认）')),
            value: true,
            onChanged: null,
          ),
          if (widget.draftText != null && widget.draftText!.isNotEmpty)
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(mozeT(context, 'Include composer draft (${_fmtBytes(draftBytes)})', '附带输入框草稿（${_fmtBytes(draftBytes)}）')),
              subtitle: !canShareDraftOrFiles
                  ? Text(
                      mozeT(
                        context,
                        'Disabled: peer lacks shared workspace access',
                        '对端未授权共享此工作区，无法发送工作区草稿',
                      ),
                    )
                  : null,
              value: _includeDraft && canShareDraftOrFiles,
              onChanged: canShareDraftOrFiles
                  ? (v) => setState(() => _includeDraft = v)
                  : null,
            ),
          if (widget.docCopy != null)
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(mozeT(context, 'Include editable document copy (${_fmtBytes(docBytes)})', '附带当前文稿副本（${_fmtBytes(docBytes)}）')),
              value: _includeDocCopy,
              onChanged: (v) => setState(() => _includeDocCopy = v),
            ),
          if (widget.attachments != null && widget.attachments!.isNotEmpty)
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(
                mozeT(
                  context,
                  'Include ${widget.attachments!.length} attachment(s) (${_fmtBytes(attBytes)})',
                  '附带 ${widget.attachments!.length} 个附件（${_fmtBytes(attBytes)}）',
                ),
              ),
              subtitle: !canShareDraftOrFiles
                  ? Text(
                      mozeT(
                        context,
                        'Disabled: peer lacks shared workspace access',
                        '对端未授权共享此工作区',
                      ),
                    )
                  : null,
              value: _includeAttachments && canShareDraftOrFiles,
              onChanged: canShareDraftOrFiles
                  ? (v) => setState(() => _includeAttachments = v)
                  : null,
            ),
          if (_statusMsg != null) ...[
            const SizedBox(height: 8),
            Text(
              _statusMsg!,
              style: MozeStyle.metadata(context).copyWith(
                color: MozeStyle.color(context, MozeTone.attention),
              ),
            ),
          ],
          const SizedBox(height: MozeStyle.inset),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(
                onPressed:
                    _busy ? null : () => Navigator.of(context).pop(false),
                child: Text(mozeT(context, 'Cancel', '取消')),
              ),
              const SizedBox(width: 8),
              FilledButton.icon(
                onPressed: _busy ? null : _sendHandoff,
                icon: _busy
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.send_to_mobile_rounded, size: 18),
                label: Text(mozeT(context, 'Send handoff', '发起交接')),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _sendHandoff() async {
    setState(() {
      _busy = true;
      _statusMsg = null;
    });
    final rec = await widget.controller.offerHandoff(
      deviceId: _selectedDeviceId,
      deviceLabel: _selectedDeviceLabel,
      workspaceScope: widget.workspaceScope,
      hasSharedWorkspaceAccess: _selectedHasSharedAccess,
      location: widget.location,
      consent: MozeContinuationConsent(
        includeLocation: true,
        includeDraft: _includeDraft,
        includeDocCopy: _includeDocCopy,
        includeAttachments: _includeAttachments,
      ),
      draftText: widget.draftText,
      docCopy: widget.docCopy,
      attachments: widget.attachments,
    );
    if (!mounted) return;
    if (rec != null) {
      Navigator.of(context).pop(true);
      return;
    }
    setState(() {
      _busy = false;
      _statusMsg = widget.controller.lastError ??
          mozeT(
            context,
            'Receipt dropped; use “Verify state” to check without resending.',
            '回执未收到；请点击“核对状态”只读确认，不会重复写入。',
          );
    });
  }
}

/// F5: Receiver banner allowing Accept / Later / Reject with IME guard and zero auto-send.
class MozeIncomingHandoffBanner extends StatelessWidget {
  const MozeIncomingHandoffBanner({
    super.key,
    required this.item,
    required this.workspaceScope,
    required this.controller,
    required this.isComposing,
    required this.onAccepted,
  });

  final MozeContinuationHandoffRecord item;
  final String workspaceScope;
  final MozeContinuationController controller;
  final bool isComposing;
  final ValueChanged<MozeContinuationHandoffRecord> onAccepted;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final threadTitle = (item.location['title'] as String?) ??
        (item.location['threadTitle'] as String?) ??
        'Continuation handoff';
    return Container(
      margin: const EdgeInsets.fromLTRB(
        MozeStyle.gutter,
        8,
        MozeStyle.gutter,
        4,
      ),
      padding: const EdgeInsets.all(MozeStyle.inset),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.65),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: MozeStyle.color(context, MozeTone.active)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.devices_rounded, size: 18),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  mozeT(
                    context,
                    'Continue from ${item.deviceId}: $threadTitle',
                    '来自另一台设备的接续：$threadTitle',
                  ),
                  style: Theme.of(context).textTheme.titleSmall,
                ),
              ),
            ],
          ),
          if (item.draftText != null && item.draftText!.isNotEmpty) ...[
            const SizedBox(height: 6),
            MozeSelectableText(
              item.draftText!,
              style: MozeStyle.metadata(context),
            ),
          ],
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            children: [
              FilledButton(
                onPressed: () async {
                  final res = await controller.respond(
                    item: item,
                    decision: 'accept',
                    workspaceScope: workspaceScope,
                    isComposing: isComposing,
                  );
                  if (res != null) {
                    onAccepted(res);
                  } else if (context.mounted && controller.lastError != null) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text(controller.lastError!)),
                    );
                  }
                },
                child: Text(mozeT(context, 'Accept', '接收并定位')),
              ),
              OutlinedButton(
                onPressed: () => controller.respond(
                  item: item,
                  decision: 'later',
                  workspaceScope: workspaceScope,
                ),
                child: Text(mozeT(context, 'Later', '稍后')),
              ),
              TextButton(
                onPressed: () => controller.respond(
                  item: item,
                  decision: 'reject',
                  workspaceScope: workspaceScope,
                ),
                child: Text(mozeT(context, 'Decline', '拒绝')),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
