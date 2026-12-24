// Moze 0.7.0 F4 follow-ups: source binding, verification, manual evidence,
// nudge drafts (never auto-sent), snooze/cancel/reopen and reminder sync.
import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../widgets/moze_product_components.dart';
import '../v060/source_ref.dart';
import 'action_schedule_700.dart';
import 'assistant_store_700.dart';
import 'delegation_voice_700.dart';
import 'followup_watch_700.dart';
import 'island_shell_700.dart';
import 'v070_assistant_center.dart';
import 'v070_followup_evidence.dart';
import 'v070_followup_sources.dart';
import 'v070_ui_common.dart';

class MozeV070FollowUpBinding {
  const MozeV070FollowUpBinding({
    required this.title,
    required this.deliverable,
    required this.category,
    required this.evidenceKind,
    required this.dueAtMs,
    this.counterpartName,
    this.counterpartAddress,
    this.accountId,
    this.threadId,
    this.deviceId,
    this.deliverableName,
    this.deliverableDigest,
    this.sourceBotId,
    this.sourceThreadId,
    this.sourceMessageId,
    this.activate = true,
  });

  final String title;
  final String deliverable;
  final MozeFollowUpCategory category;
  final String evidenceKind;
  final int dueAtMs;
  final String? counterpartName;
  final String? counterpartAddress;
  final String? accountId;
  final String? threadId;
  final String? deviceId;
  final String? deliverableName;
  final String? deliverableDigest;
  final String? sourceBotId;
  final String? sourceThreadId;
  final String? sourceMessageId;
  final bool activate;
}

Future<MozeV070FollowUpBinding?> showMozeV070FollowUpBindingSheet(
  BuildContext context, {
  String? initialTitle,
  String? initialDeliverable,
  MozeFollowUpCategory initialCategory = MozeFollowUpCategory.waitingThem,
  String? initialCounterpart,
  String? initialCounterpartAddress,
  String? initialAccountId,
  String? initialThreadId,
  String? initialDeviceId,
  String? initialDeliverableName,
  String? initialDeliverableDigest,
  String? initialSourceBotId,
  String? initialSourceThreadId,
  String? initialSourceMessageId,
  int? initialDueAtMs,
  String? initialEvidenceKind,
}) {
  return showModalBottomSheet<MozeV070FollowUpBinding>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (sheetContext) => Padding(
      padding: EdgeInsets.fromLTRB(
        0,
        0,
        0,
        MediaQuery.viewInsetsOf(sheetContext).bottom,
      ),
      child: _FollowUpBindingSheet(
        initialTitle: initialTitle ?? '',
        initialDeliverable: initialDeliverable ?? '',
        initialCategory: initialCategory,
        initialCounterpart: initialCounterpart,
        initialCounterpartAddress: initialCounterpartAddress,
        initialAccountId: initialAccountId,
        initialThreadId: initialThreadId,
        initialDeviceId: initialDeviceId,
        initialDeliverableName: initialDeliverableName,
        initialDeliverableDigest: initialDeliverableDigest,
        initialSourceBotId: initialSourceBotId,
        initialSourceThreadId: initialSourceThreadId,
        initialSourceMessageId: initialSourceMessageId,
        initialDueAtMs: initialDueAtMs,
        initialEvidenceKind: initialEvidenceKind,
      ),
    ),
  );
}

class _FollowUpBindingSheet extends StatefulWidget {
  const _FollowUpBindingSheet({
    required this.initialTitle,
    required this.initialDeliverable,
    required this.initialCategory,
    this.initialCounterpart,
    this.initialCounterpartAddress,
    this.initialAccountId,
    this.initialThreadId,
    this.initialDeviceId,
    this.initialDeliverableName,
    this.initialDeliverableDigest,
    this.initialSourceBotId,
    this.initialSourceThreadId,
    this.initialSourceMessageId,
    this.initialDueAtMs,
    this.initialEvidenceKind,
  });

  final String initialTitle;
  final String initialDeliverable;
  final MozeFollowUpCategory initialCategory;
  final String? initialCounterpart;
  final String? initialCounterpartAddress;
  final String? initialAccountId;
  final String? initialThreadId;
  final String? initialDeviceId;
  final String? initialDeliverableName;
  final String? initialDeliverableDigest;
  final String? initialSourceBotId;
  final String? initialSourceThreadId;
  final String? initialSourceMessageId;
  final int? initialDueAtMs;
  final String? initialEvidenceKind;

  @override
  State<_FollowUpBindingSheet> createState() => _FollowUpBindingSheetState();
}

class _FollowUpBindingSheetState extends State<_FollowUpBindingSheet> {
  late final TextEditingController _title;
  late final TextEditingController _deliverable;
  late final TextEditingController _counterpart;
  late final TextEditingController _contact;
  late final TextEditingController _account;
  late final TextEditingController _thread;
  late final TextEditingController _device;
  late final TextEditingController _fileName;
  late final TextEditingController _digest;
  late MozeFollowUpCategory _category;
  late String _evidence;
  late int _dueAtMs;
  final _sourceReader = MozeV070FollowUpSourceReader.shared;
  List<MozeV070ConnectedMailAccount> _mailAccounts = const [];
  List<String> _unavailableMailSources = const [];
  bool _loadingMailAccounts = true;
  MozeV070OriginalMessageHit? _linkedMessage;
  String? _error;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now().millisecondsSinceEpoch;
    _title = TextEditingController(text: widget.initialTitle);
    _deliverable = TextEditingController(text: widget.initialDeliverable);
    _counterpart = TextEditingController(text: widget.initialCounterpart ?? '');
    _contact =
        TextEditingController(text: widget.initialCounterpartAddress ?? '');
    _account = TextEditingController(text: widget.initialAccountId ?? '');
    _thread = TextEditingController(text: widget.initialThreadId ?? '');
    _device = TextEditingController(text: widget.initialDeviceId ?? '');
    _fileName = TextEditingController(
      text: widget.initialDeliverableName ??
          (widget.initialDeliverable.trim().isEmpty
              ? ''
              : widget.initialDeliverable.trim().split('\n').first.substring(
                    0,
                    widget.initialDeliverable
                        .trim()
                        .split('\n')
                        .first
                        .length
                        .clamp(0, 60),
                  )),
    );
    _digest = TextEditingController(
      text: widget.initialDeliverableDigest ?? '',
    );
    _category = widget.initialCategory;
    _evidence =
        widget.initialEvidenceKind ?? _defaultEvidence(widget.initialCategory);
    _dueAtMs =
        widget.initialDueAtMs ?? now + const Duration(hours: 2).inMilliseconds;
    if ((widget.initialSourceThreadId ?? '').trim().isNotEmpty ||
        (widget.initialSourceMessageId ?? '').trim().isNotEmpty) {
      _linkedMessage = MozeV070OriginalMessageHit(
        botId: widget.initialSourceBotId?.trim() ?? '',
        threadId: widget.initialSourceThreadId?.trim() ?? '',
        messageId: widget.initialSourceMessageId?.trim() ?? '',
        title: '',
        snippet: '',
      );
    }
    unawaited(_loadMailAccounts());
  }

  Future<void> _loadMailAccounts() async {
    if (mounted && !_loadingMailAccounts) {
      setState(() {
        _loadingMailAccounts = true;
      });
    }
    final result = await _sourceReader.loadMailAccounts();
    if (!mounted) return;
    setState(() {
      _mailAccounts = result.accounts;
      _unavailableMailSources = result.unavailableSources;
      _loadingMailAccounts = false;
    });
  }

  Future<void> _pickOriginalMessage() async {
    final hit = await showModalBottomSheet<MozeV070OriginalMessageHit>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (_) => const _OriginalMessagePicker(),
    );
    if (hit == null || !mounted) return;
    setState(() => _linkedMessage = hit);
  }

  String _defaultEvidence(MozeFollowUpCategory category) =>
      category == MozeFollowUpCategory.waitingDeviceOrRun
          ? 'file_received'
          : 'external_confirmation';

  @override
  void dispose() {
    _title.dispose();
    _deliverable.dispose();
    _counterpart.dispose();
    _contact.dispose();
    _account.dispose();
    _thread.dispose();
    _device.dispose();
    _fileName.dispose();
    _digest.dispose();
    super.dispose();
  }

  List<(String, String)> _evidenceOptions(MozeFollowUpCategory category) {
    if (category == MozeFollowUpCategory.waitingDeviceOrRun) {
      return [
        ('file_received', mozeV070Label(context, 'File received', '文件到达并核对')),
        (
          'device_receipt',
          mozeV070Label(context, 'Device/task receipt', '设备或任务回执')
        ),
        ('manual', mozeV070Label(context, 'Manual evidence', '手动证据')),
      ];
    }
    if (category == MozeFollowUpCategory.oweThem) {
      return [
        ('manual', mozeV070Label(context, 'Manual evidence', '手动证据')),
        ('device_receipt', mozeV070Label(context, 'Device receipt', '设备回执')),
      ];
    }
    return [
      (
        'external_confirmation',
        mozeV070Label(context, 'Bound external confirmation', '绑定外部确认')
      ),
      ('manual', mozeV070Label(context, 'Manual evidence', '手动证据')),
    ];
  }

  void _submit({required bool activate}) {
    final title = _title.text.trim();
    final deliverable = _deliverable.text.trim();
    if (title.isEmpty) {
      setState(() => _error =
          mozeV070Label(context, 'Enter what to follow up', '请填写要跟进的事项'));
      return;
    }
    if (deliverable.isEmpty) {
      setState(() => _error = mozeV070Label(
          context, 'Enter the deliverable or condition', '请填写交付物或核对条件'));
      return;
    }
    final account = _account.text.trim();
    final thread = _thread.text.trim();
    final contact = _contact.text.trim();
    final device = _device.text.trim();
    if (_category == MozeFollowUpCategory.waitingThem &&
        _evidence == 'external_confirmation' &&
        (account.isEmpty || thread.isEmpty || contact.isEmpty)) {
      setState(() => _error = mozeV070Label(
            context,
            'External confirmation needs a specific authorized account, contact address and conversation/thread. Choose manual evidence if you do not have all three.',
            '自动核对外部确认必须绑定具体授权账号、联系人邮箱与邮件线程；缺少任一项时请选择“手动证据”。',
          ));
      return;
    }
    if (_category == MozeFollowUpCategory.waitingThem &&
        _evidence == 'external_confirmation') {
      final selected = _mailAccounts
          .where((candidate) => candidate.id == account)
          .firstOrNull;
      if (selected != null && !selected.supportsAutoCheck) {
        setState(() => _error = mozeV070Label(
              context,
              'This direct IMAP mailbox is available for manual context, but automatic confirmation checking currently needs a connected Gmail or Outlook account.',
              '这个 IMAP 邮箱可用于手动核对，但当前自动确认核查需要已连接的 Gmail 或 Outlook 账号。',
            ));
        return;
      }
    }
    if (_category == MozeFollowUpCategory.waitingDeviceOrRun &&
        _evidence != 'manual' &&
        device.isEmpty) {
      setState(() => _error = mozeV070Label(
            context,
            'Bind a specific device or task for this receipt.',
            '请绑定具体设备或任务作为回执来源。',
          ));
      return;
    }
    final digest = _digest.text.trim().toLowerCase();
    if (digest.isNotEmpty && !RegExp(r'^[a-f0-9]{64}$').hasMatch(digest)) {
      setState(() => _error = mozeV070Label(
            context,
            'SHA-256 must be 64 lowercase hexadecimal characters.',
            'SHA-256 摘要需为 64 位小写十六进制。',
          ));
      return;
    }
    Navigator.pop(
      context,
      MozeV070FollowUpBinding(
        title: title,
        deliverable: deliverable,
        category: _category,
        evidenceKind: _evidence,
        dueAtMs: _dueAtMs,
        counterpartName:
            _counterpart.text.trim().isEmpty ? null : _counterpart.text.trim(),
        counterpartAddress: contact.isEmpty ? null : contact,
        accountId: account.isEmpty ? null : account,
        threadId: thread.isEmpty ? null : thread,
        deviceId: device.isEmpty ? null : device,
        deliverableName:
            _fileName.text.trim().isEmpty ? null : _fileName.text.trim(),
        deliverableDigest: digest.isEmpty ? null : digest,
        sourceBotId: (_linkedMessage?.botId ?? '').trim().isEmpty
            ? null
            : _linkedMessage!.botId.trim(),
        sourceThreadId: (_linkedMessage?.threadId ?? '').trim().isEmpty
            ? null
            : _linkedMessage!.threadId.trim(),
        sourceMessageId: (_linkedMessage?.messageId ?? '').trim().isEmpty
            ? null
            : _linkedMessage!.messageId.trim(),
        activate: activate,
      ),
    );
  }

  String _mailServiceLabel(String service) => switch (service) {
        'gmail' => 'Gmail',
        'outlook' => 'Outlook',
        'imap' => mozeV070Label(context, 'Mailbox (IMAP)', '邮箱（IMAP）'),
        _ => service,
      };

  Widget _mailAccountsSection(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final selected = _account.text.trim();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                mozeV070Label(context, 'Authorized mail accounts', '已授权的邮箱账号'),
                style: Theme.of(context).textTheme.titleSmall,
              ),
            ),
            if (_loadingMailAccounts)
              const Padding(
                padding: EdgeInsets.all(10),
                child: SizedBox.square(
                  dimension: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              )
            else
              IconButton(
                key: const ValueKey('v070-followup-refresh-accounts'),
                tooltip: mozeV070Label(context, 'Refresh accounts', '刷新账号'),
                onPressed: () => unawaited(_loadMailAccounts()),
                icon: const Icon(Icons.refresh, size: 20),
              ),
          ],
        ),
        if (!_loadingMailAccounts && _mailAccounts.isNotEmpty)
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              for (final account in _mailAccounts)
                ChoiceChip(
                  key: ValueKey(
                      'v070-followup-account-chip-${account.service}-${account.id}'),
                  materialTapTargetSize: MaterialTapTargetSize.padded,
                  selected: selected == account.id,
                  onSelected: account.active && account.supportsAutoCheck
                      ? (_) => setState(() => _account.text = account.id)
                      : null,
                  label: Text(
                    '${_mailServiceLabel(account.service)} · ${account.label}'
                    '${account.active ? '' : ' · ${account.status}'}'
                    '${account.supportsAutoCheck ? '' : ' · ${mozeV070Label(context, "manual only", "仅手动")}'}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
          ),
        if (!_loadingMailAccounts &&
            _mailAccounts.isEmpty &&
            _unavailableMailSources.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              mozeV070Label(
                context,
                'No authorized mailbox was found. You can still bind a manual confirmation or choose an original message; “not connected” never means the other side did not reply.',
                '没有找到已授权的邮箱账号。仍可记录手动确认或选择原消息；“未连接”不会被当作对方没有回复。',
              ),
              style: Theme.of(context)
                  .textTheme
                  .bodySmall
                  ?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ),
        if (_unavailableMailSources.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              mozeV070Label(
                context,
                'Some account sources are unavailable: ${_unavailableMailSources.join(", ")}. Manual evidence remains available.',
                '部分账号来源暂不可用：${_unavailableMailSources.join("、")}。仍可使用手动证据。',
              ),
              style: Theme.of(context)
                  .textTheme
                  .bodySmall
                  ?.copyWith(color: scheme.error),
            ),
          ),
      ],
    );
  }

  Widget _linkedMessageSection(BuildContext context) {
    final linked = _linkedMessage;
    final scheme = Theme.of(context).colorScheme;
    final reference = linked == null
        ? ''
        : [
            if (linked.title.trim().isNotEmpty) linked.title.trim(),
            if (linked.snippet.trim().isNotEmpty) linked.snippet.trim(),
            if (linked.threadId.isNotEmpty) linked.threadId,
            if (linked.messageId.isNotEmpty) linked.messageId,
          ].join(' · ');
    return MozeV070IslandSurface(
      key: const ValueKey('v070-followup-linked-message'),
      tone: MozeV070IslandTone.subtle,
      padding: const EdgeInsets.fromLTRB(12, 9, 10, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.link_outlined, size: 18, color: scheme.primary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  mozeV070Label(context, 'Original message', '原消息'),
                  style: Theme.of(context).textTheme.titleSmall,
                ),
              ),
              TextButton(
                key: const ValueKey('v070-followup-pick-message'),
                onPressed: _pickOriginalMessage,
                child: Text(linked == null
                    ? mozeV070Label(context, 'Choose', '选择')
                    : mozeV070Label(context, 'Change', '更换')),
              ),
              if (linked != null)
                IconButton(
                  key: const ValueKey('v070-followup-clear-message'),
                  tooltip: mozeV070Label(context, 'Remove link', '移除关联'),
                  onPressed: () => setState(() => _linkedMessage = null),
                  icon: const Icon(Icons.close, size: 18),
                ),
            ],
          ),
          if (linked == null)
            Text(
              mozeV070Label(
                context,
                'Link a chat message for returning to its source. An assistant reply in that chat never counts as external confirmation.',
                '可关联原聊天消息，方便回到出处；聊天里的助手回复永远不会被当作外部确认。',
              ),
              style: Theme.of(context)
                  .textTheme
                  .bodySmall
                  ?.copyWith(color: scheme.onSurfaceVariant),
            )
          else
            Text(
              reference.isEmpty
                  ? mozeV070Label(context, 'Linked', '已关联')
                  : reference,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall,
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final options = _evidenceOptions(_category);
    final validEvidence =
        options.any((o) => o.$1 == _evidence) ? _evidence : options.first.$1;
    if (validEvidence != _evidence) _evidence = validEvidence;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            mozeV070Label(context, 'Follow this up', '跟进这件事'),
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 4),
          Text(
            mozeV070Label(
              context,
              'Nothing is sent automatically. Completion requires a bound source or your explicit manual evidence.',
              '不会自动发送消息。只有绑定来源的真实证据，或你明确记录的手动证据，才会标记完成。',
            ),
            style: Theme.of(context)
                .textTheme
                .bodySmall
                ?.copyWith(color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: 12),
          MozeV070EditableField(
            key: const ValueKey('v070-followup-title'),
            controller: _title,
            label: mozeV070Label(context, 'What to follow up', '跟进事项'),
          ),
          const SizedBox(height: 10),
          MozeV070EditableField(
            key: const ValueKey('v070-followup-deliverable'),
            controller: _deliverable,
            label:
                mozeV070Label(context, 'Deliverable / condition', '交付物或核对条件'),
            maxLines: 2,
          ),
          const SizedBox(height: 10),
          DropdownButtonFormField<MozeFollowUpCategory>(
            key: const ValueKey('v070-followup-category'),
            initialValue: _category,
            decoration: InputDecoration(
              labelText: mozeV070Label(context, 'Kind', '类型'),
              isDense: true,
              border: const OutlineInputBorder(),
            ),
            items: [
              DropdownMenuItem(
                value: MozeFollowUpCategory.waitingThem,
                child: Text(
                    mozeV070Label(context, 'Waiting for them', '等对方回复/兑现')),
              ),
              DropdownMenuItem(
                value: MozeFollowUpCategory.oweThem,
                child: Text(mozeV070Label(context, 'I owe them', '我答应对方')),
              ),
              DropdownMenuItem(
                value: MozeFollowUpCategory.waitingDeviceOrRun,
                child: Text(mozeV070Label(
                    context, 'Waiting for device/task', '等设备或任务结果')),
              ),
            ],
            onChanged: (v) {
              if (v == null) return;
              setState(() {
                _category = v;
                _evidence = _defaultEvidence(v);
                _error = null;
              });
            },
          ),
          const SizedBox(height: 10),
          DropdownButtonFormField<String>(
            key: ValueKey('v070-followup-evidence-$_category'),
            initialValue: validEvidence,
            decoration: InputDecoration(
              labelText: mozeV070Label(context, 'Completion evidence', '完成证据'),
              isDense: true,
              border: const OutlineInputBorder(),
            ),
            items: [
              for (final o in options)
                DropdownMenuItem(value: o.$1, child: Text(o.$2)),
            ],
            onChanged: (v) {
              if (v != null) setState(() => _evidence = v);
            },
          ),
          const SizedBox(height: 10),
          InkWell(
            key: const ValueKey('v070-followup-due'),
            borderRadius: BorderRadius.circular(6),
            onTap: () async {
              final next = await mozeV070PickDateTime(
                context,
                initialMs: _dueAtMs,
                tzOffsetMinutes: DateTime.now().timeZoneOffset.inMinutes,
              );
              if (next != null && mounted) setState(() => _dueAtMs = next);
            },
            child: InputDecorator(
              decoration: InputDecoration(
                labelText: mozeV070Label(context, 'Due / check at', '到期/核对时间'),
                isDense: true,
                border: const OutlineInputBorder(),
                suffixIcon: const Icon(Icons.schedule_outlined, size: 18),
              ),
              child: Text(
                mozeV070DateTimeText(
                  _dueAtMs,
                  DateTime.now().timeZoneOffset.inMinutes,
                ),
              ),
            ),
          ),
          const SizedBox(height: 10),
          MozeV070EditableField(
            key: const ValueKey('v070-followup-counterpart'),
            controller: _counterpart,
            label:
                mozeV070Label(context, 'Counterpart (display name)', '对方（显示名）'),
          ),
          const SizedBox(height: 10),
          MozeV070EditableField(
            key: const ValueKey('v070-followup-contact'),
            controller: _contact,
            keyboardType: TextInputType.emailAddress,
            label: mozeV070Label(
              context,
              'Counterpart address / verifiable handle',
              '联系人邮箱或可核实账号',
            ),
          ),
          const SizedBox(height: 10),
          MozeV070EditableField(
            key: const ValueKey('v070-followup-account'),
            controller: _account,
            label: mozeV070Label(context,
                'Bound account ID (optional for manual)', '绑定账号 ID（手动证据可留空）'),
          ),
          const SizedBox(height: 6),
          _mailAccountsSection(context),
          const SizedBox(height: 10),
          MozeV070EditableField(
            key: const ValueKey('v070-followup-thread'),
            controller: _thread,
            label: mozeV070Label(context,
                'Bound conversation / email thread ID', '绑定会话/邮件线程 ID'),
          ),
          const SizedBox(height: 8),
          _linkedMessageSection(context),
          const SizedBox(height: 10),
          MozeV070EditableField(
            key: const ValueKey('v070-followup-device'),
            controller: _device,
            label:
                mozeV070Label(context, 'Bound device / task ID', '绑定设备/任务 ID'),
          ),
          const SizedBox(height: 10),
          MozeV070EditableField(
            key: const ValueKey('v070-followup-file'),
            controller: _fileName,
            label: mozeV070Label(
                context, 'Expected file name (optional)', '预期文件名（可选）'),
          ),
          const SizedBox(height: 10),
          MozeV070EditableField(
            key: const ValueKey('v070-followup-digest'),
            controller: _digest,
            label: mozeV070Label(
                context, 'Expected SHA-256 (optional)', '预期 SHA-256（可选）'),
          ),
          if (_error != null) ...[
            const SizedBox(height: 10),
            Text(
              _error!,
              key: const ValueKey('v070-followup-error'),
              style: TextStyle(color: scheme.error),
            ),
          ],
          const SizedBox(height: 14),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            alignment: WrapAlignment.end,
            children: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(mozeV070Label(context, 'Cancel', '取消')),
              ),
              OutlinedButton(
                key: const ValueKey('v070-followup-suggest'),
                onPressed: () => _submit(activate: false),
                child:
                    Text(mozeV070Label(context, 'Save as suggestion', '先存为建议')),
              ),
              FilledButton(
                key: const ValueKey('v070-followup-confirm'),
                onPressed: () => _submit(activate: true),
                child:
                    Text(mozeV070Label(context, 'Enable follow-up', '确认启用跟进')),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _OriginalMessagePicker extends StatefulWidget {
  const _OriginalMessagePicker();

  @override
  State<_OriginalMessagePicker> createState() => _OriginalMessagePickerState();
}

class _OriginalMessagePickerState extends State<_OriginalMessagePicker> {
  final _controller = TextEditingController();
  Timer? _debounce;
  List<MozeV070OriginalMessageHit> _hits = const [];
  bool _loading = false;
  bool _searched = false;
  String? _error;
  int _seq = 0;

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.dispose();
    super.dispose();
  }

  void _changed(String value) {
    _debounce?.cancel();
    if (value.trim().isEmpty) {
      _seq++;
      setState(() {
        _hits = const [];
        _loading = false;
        _searched = false;
        _error = null;
      });
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 350), () {
      unawaited(_search());
    });
  }

  Future<void> _search() async {
    final query = _controller.text.trim();
    if (query.isEmpty) return;
    final seq = ++_seq;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final hits =
          await MozeV070FollowUpSourceReader.shared.searchOriginalMessages(
        query,
      );
      if (!mounted || seq != _seq) return;
      setState(() {
        _hits = hits;
        _loading = false;
        _searched = true;
      });
    } catch (_) {
      if (!mounted || seq != _seq) return;
      setState(() {
        _hits = const [];
        _loading = false;
        _searched = true;
        _error = mozeV070Label(
          context,
          'Original-message search is unavailable right now. Retry or use manual evidence.',
          '暂时无法搜索原消息，可重试或改用手动证据。',
        );
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      height: MediaQuery.sizeOf(context).height * 0.68,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              mozeV070Label(context, 'Choose original message', '选择原消息'),
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 4),
            Text(
              mozeV070Label(
                context,
                'Search returns only messages already visible in this workspace. The link is provenance; it does not turn a Moze reply into external confirmation.',
                '搜索只返回当前工作区已可见的消息。这个关联只用于追溯出处，不会把 Moze 的回复变成外部确认。',
              ),
              style: Theme.of(context)
                  .textTheme
                  .bodySmall
                  ?.copyWith(color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 10),
            TextField(
              key: const ValueKey('v070-followup-message-query'),
              controller: _controller,
              autofocus: true,
              textInputAction: TextInputAction.search,
              onChanged: _changed,
              onSubmitted: (_) {
                _debounce?.cancel();
                unawaited(_search());
              },
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.search),
                suffixIcon: _controller.text.isEmpty
                    ? null
                    : IconButton(
                        tooltip: mozeV070Label(context, 'Clear', '清除'),
                        onPressed: () {
                          _controller.clear();
                          _changed('');
                        },
                        icon: const Icon(Icons.close),
                      ),
                labelText:
                    mozeV070Label(context, 'Message text or topic', '消息内容或主题'),
                border: const OutlineInputBorder(),
                isDense: true,
              ),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : _error != null
                      ? Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(_error!,
                                  textAlign: TextAlign.center,
                                  style: TextStyle(color: scheme.error)),
                              const SizedBox(height: 8),
                              OutlinedButton(
                                onPressed: () => unawaited(_search()),
                                child:
                                    Text(mozeV070Label(context, 'Retry', '重试')),
                              ),
                            ],
                          ),
                        )
                      : _hits.isEmpty
                          ? Center(
                              child: Text(
                                _searched
                                    ? mozeV070Label(
                                        context,
                                        'No matching message in this workspace.',
                                        '当前工作区没有匹配的消息。',
                                      )
                                    : mozeV070Label(
                                        context,
                                        'Enter a keyword to search.',
                                        '输入关键词开始搜索。',
                                      ),
                              ),
                            )
                          : ListView.separated(
                              itemCount: _hits.length,
                              separatorBuilder: (_, __) =>
                                  const Divider(height: 1),
                              itemBuilder: (_, index) {
                                final hit = _hits[index];
                                final title = hit.title.isEmpty
                                    ? mozeV070Label(
                                        context, 'Original message', '原消息')
                                    : hit.title;
                                final detail = [
                                  if (hit.snippet.isNotEmpty) hit.snippet,
                                  if (hit.threadId.isNotEmpty) hit.threadId,
                                ].join(' · ');
                                return ListTile(
                                  key: ValueKey(
                                      'v070-followup-message-${hit.messageId}-${hit.threadId}'),
                                  contentPadding: EdgeInsets.zero,
                                  leading:
                                      const Icon(Icons.chat_bubble_outline),
                                  title: Text(title,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis),
                                  subtitle: detail.isEmpty
                                      ? null
                                      : Text(detail,
                                          maxLines: 3,
                                          overflow: TextOverflow.ellipsis),
                                  onTap: () => Navigator.pop(context, hit),
                                );
                              },
                            ),
            ),
          ],
        ),
      ),
    );
  }
}

String mozeV070FollowUpStatusLabel(
  BuildContext context,
  MozeFollowUpStatus status,
) =>
    switch (status) {
      MozeFollowUpStatus.suggested => mozeV070Label(context, 'Suggested', '建议'),
      MozeFollowUpStatus.active => mozeV070Label(context, 'Active', '跟进中'),
      MozeFollowUpStatus.newReply =>
        mozeV070Label(context, 'New reply · unverified', '有新回复 · 未兑现'),
      MozeFollowUpStatus.fulfilled =>
        mozeV070Label(context, 'Completed', '已完成'),
      MozeFollowUpStatus.cancelled =>
        mozeV070Label(context, 'Cancelled', '已取消'),
      MozeFollowUpStatus.snoozed => mozeV070Label(context, 'Snoozed', '暂时静音'),
      MozeFollowUpStatus.unknown =>
        mozeV070Label(context, 'Still unverified', '还无法核实'),
    };

MozeTone mozeV070FollowUpTone(MozeFollowUpStatus status) => switch (status) {
      MozeFollowUpStatus.fulfilled => MozeTone.active,
      MozeFollowUpStatus.cancelled ||
      MozeFollowUpStatus.unknown =>
        MozeTone.attention,
      MozeFollowUpStatus.newReply => MozeTone.attention,
      _ => MozeTone.neutral,
    };

String mozeV070FollowUpCategoryLabel(
  BuildContext context,
  MozeFollowUpCategory category,
) =>
    switch (category) {
      MozeFollowUpCategory.oweThem =>
        mozeV070Label(context, 'I owe them', '我答应对方'),
      MozeFollowUpCategory.waitingThem =>
        mozeV070Label(context, 'Waiting for them', '等对方回复'),
      MozeFollowUpCategory.waitingDeviceOrRun =>
        mozeV070Label(context, 'Waiting for device/task', '等设备或任务'),
    };

String mozeV070EvidenceLabel(BuildContext context, String kind) =>
    switch (kind) {
      'external_confirmation' =>
        mozeV070Label(context, 'Bound external confirmation', '绑定外部确认'),
      'file_received' =>
        mozeV070Label(context, 'Verified file received', '核对到的文件到达'),
      'device_receipt' =>
        mozeV070Label(context, 'Device/task receipt', '设备或任务回执'),
      'manual' => mozeV070Label(context, 'Manual evidence', '手动证据'),
      _ => kind,
    };

class MozeV070FollowUpsPage extends StatefulWidget {
  const MozeV070FollowUpsPage({
    super.key,
    required this.workspaceScope,
    this.onOpenSource,
    this.focusCaseId,
  });

  final String workspaceScope;
  final Future<void> Function(MozeFollowUpCase item)? onOpenSource;
  final String? focusCaseId;

  @override
  State<MozeV070FollowUpsPage> createState() => _MozeV070FollowUpsPageState();
}

class _MozeV070FollowUpsPageState extends State<MozeV070FollowUpsPage> {
  final _store = MozeAssistant700Store.shared;
  int _manualSeq = 0;
  bool _checkingSources = false;

  @override
  void initState() {
    super.initState();
    _store.addListener(_changed);
    unawaited(_store.ensureLoaded(widget.workspaceScope));
  }

  @override
  void dispose() {
    _store.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _checkSources({String? caseId}) async {
    if (_checkingSources) return;
    setState(() => _checkingSources = true);
    try {
      final outcomes = await MozeV070FollowUpEvidenceChecker.shared
          .checkWorkspace(widget.workspaceScope, caseId: caseId);
      await MozeV070AssistantCenter.shared
          .syncReminders(widget.workspaceScope, throwOnFailure: true);
      if (!mounted) return;
      if (outcomes.isEmpty) {
        mozeV070Report(
          context,
          mozeV070Label(
            context,
            'No bound external follow-up is ready to check.',
            '当前没有可自动核对的外部确认跟进。',
          ),
        );
        return;
      }
      if (caseId != null) {
        mozeV070Report(
          context,
          outcomes.first.message,
          error: outcomes.first.status == MozeFollowUpStatus.unknown,
        );
        return;
      }
      final fulfilled = outcomes
          .where((item) => item.status == MozeFollowUpStatus.fulfilled)
          .length;
      final newReply = outcomes
          .where((item) => item.status == MozeFollowUpStatus.newReply)
          .length;
      final unavailable = outcomes.where((item) => !item.checkedSource).length;
      final noNew = outcomes.length - fulfilled - newReply - unavailable;
      final parts = <String>[
        if (fulfilled > 0)
          mozeV070Label(context, '$fulfilled completed', '$fulfilled 项已核实完成'),
        if (newReply > 0)
          mozeV070Label(context, '$newReply new reply', '$newReply 项有新回复'),
        if (noNew > 0)
          mozeV070Label(context, '$noNew no new evidence', '$noNew 项暂无新证据'),
        if (unavailable > 0)
          mozeV070Label(
              context, '$unavailable unavailable', '$unavailable 项来源不可用'),
      ];
      mozeV070Report(
        context,
        parts.join(' · '),
        error: fulfilled == 0 && unavailable == outcomes.length,
      );
    } catch (e) {
      if (mounted) {
        mozeV070Report(
          context,
          mozeV070FailureText(
            context,
            e,
            mozeV070Label(context, 'Could not check mail sources', '无法核对邮箱来源'),
          ),
          error: true,
        );
      }
    } finally {
      if (mounted) setState(() => _checkingSources = false);
    }
  }

  Future<void> _add() async {
    final binding = await showMozeV070FollowUpBindingSheet(context);
    if (!mounted || binding == null) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final id =
        'case_user_${now}_${DateTime.now().microsecond % 1000}_${++_manualSeq}';
    final c = MozeFollowUpCase(
      id: id,
      workspace: widget.workspaceScope,
      category: binding.category,
      title: binding.title,
      deliverable: binding.deliverable,
      deliverableName: binding.deliverableName,
      deliverableDigest: binding.deliverableDigest,
      dueAtMs: binding.dueAtMs,
      createdAtMs: now,
      counterpartName: binding.counterpartName,
      counterpartAddress: binding.counterpartAddress,
      counterpartAccountId: binding.accountId,
      counterpartThreadId: binding.threadId,
      sourceBotId: binding.sourceBotId,
      sourceThreadId: binding.sourceThreadId,
      sourceMessageId: binding.sourceMessageId,
      evidenceKind: binding.evidenceKind,
      evidenceSourceId:
          binding.deviceId ?? binding.threadId ?? binding.accountId,
      status: binding.activate
          ? MozeFollowUpStatus.active
          : MozeFollowUpStatus.suggested,
      allowedAccounts:
          binding.accountId == null ? const [] : [binding.accountId!],
      allowedThreadIds:
          binding.threadId == null ? const [] : [binding.threadId!],
      allowedDeviceIds:
          binding.deviceId == null ? const [] : [binding.deviceId!],
    );
    try {
      await _store.upsertCase(widget.workspaceScope, c);
      if (mounted) {
        mozeV070Report(
          context,
          binding.activate
              ? mozeV070Label(context, 'Follow-up enabled', '已启用跟进')
              : mozeV070Label(context, 'Saved as suggestion', '已保存为建议'),
        );
      }
    } catch (e) {
      if (mounted) {
        mozeV070Report(
          context,
          mozeV070FailureText(
              context, e, mozeV070Label(context, 'Could not save', '保存失败')),
          error: true,
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final cases = _store.casesFor(widget.workspaceScope);
    final open = cases
        .where((c) =>
            c.status == MozeFollowUpStatus.active ||
            c.status == MozeFollowUpStatus.newReply ||
            c.status == MozeFollowUpStatus.unknown ||
            c.status == MozeFollowUpStatus.snoozed)
        .toList(growable: false);
    final suggested = cases
        .where((c) => c.status == MozeFollowUpStatus.suggested)
        .toList(growable: false);
    final closed = cases
        .where((c) =>
            c.status == MozeFollowUpStatus.fulfilled ||
            c.status == MozeFollowUpStatus.cancelled)
        .toList(growable: false);
    return MozeV070PageScaffold(
      title: mozeV070Label(context, 'Follow-ups', '跟进与证据'),
      actions: [
        IconButton(
          key: const ValueKey('v070-followups-check-sources'),
          tooltip:
              mozeV070Label(context, 'Check bound mail sources', '核对已绑定邮箱来源'),
          onPressed: _checkingSources ? null : () => unawaited(_checkSources()),
          icon: _checkingSources
              ? const SizedBox.square(
                  dimension: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.mark_email_read_outlined),
        ),
        IconButton(
          key: const ValueKey('v070-followups-add'),
          tooltip: mozeV070Label(context, 'New follow-up', '新建跟进'),
          onPressed: _add,
          icon: const Icon(Icons.add_task_outlined),
        ),
      ],
      child: ListView(
        padding: const EdgeInsets.only(bottom: 28),
        children: [
          MozeV070StoreFailureNotice(
            store: _store,
            workspace: widget.workspaceScope,
            onRetry: () => unawaited(_store.retryLoad(widget.workspaceScope)),
          ),
          if (cases.isEmpty)
            MozeV070Empty(
              icon: Icons.fact_check_outlined,
              title: mozeV070Label(context, 'No follow-ups yet', '还没有跟进事项'),
              message: mozeV070Label(
                context,
                'Set a deadline for a reply or file, or choose “Follow up” in chat. Only verified evidence or your confirmation completes it.',
                '等对方回复或交文件时可设个期限，或在聊天里选择“跟进这件事”。只有来源证据或你的手动确认才算完成。',
              ),
              action: FilledButton.tonalIcon(
                onPressed: _add,
                icon: const Icon(Icons.add_rounded, size: 18),
                label: Text(mozeV070Label(context, 'New follow-up', '新建跟进')),
              ),
            )
          else
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 4),
              child: Text(
                mozeV070Label(
                  context,
                  'Only verified evidence or your confirmation closes a follow-up. Read receipts and automatic replies don’t count.',
                  '只有来源证据或你的手动确认才能完成跟进。已读、自动回复和助手回复都不算。',
                ),
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      height: 1.5,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
              ),
            ),
          if (open.isNotEmpty)
            MozeV070Section(
              title: mozeV070Label(context, 'Active', '跟进中'),
              children: [
                for (final c in open)
                  _FollowUpCard(
                    key: ValueKey('v070-followup-${c.id}'),
                    item: c,
                    workspace: widget.workspaceScope,
                    onOpenSource: widget.onOpenSource,
                    onCheckSource: c.evidenceKind == 'external_confirmation'
                        ? () => _checkSources(caseId: c.id)
                        : null,
                    initiallyExpanded: widget.focusCaseId == c.id,
                  ),
              ],
            ),
          if (suggested.isNotEmpty)
            MozeV070Section(
              title: mozeV070Label(
                  context, 'Suggestions · not enabled', '建议 · 尚未启用'),
              children: [
                for (final c in suggested)
                  _FollowUpCard(
                    key: ValueKey('v070-followup-${c.id}'),
                    item: c,
                    workspace: widget.workspaceScope,
                    onOpenSource: widget.onOpenSource,
                    onCheckSource: c.evidenceKind == 'external_confirmation'
                        ? () => _checkSources(caseId: c.id)
                        : null,
                  ),
              ],
            ),
          if (closed.isNotEmpty)
            MozeV070Section(
              title:
                  mozeV070Label(context, 'Completed / cancelled', '已完成 / 已取消'),
              children: [
                for (final c in closed)
                  _FollowUpCard(
                    key: ValueKey('v070-followup-${c.id}'),
                    item: c,
                    workspace: widget.workspaceScope,
                    onOpenSource: widget.onOpenSource,
                  ),
              ],
            ),
        ],
      ),
    );
  }
}

class _FollowUpCard extends StatefulWidget {
  const _FollowUpCard({
    super.key,
    required this.item,
    required this.workspace,
    this.onOpenSource,
    this.onCheckSource,
    this.initiallyExpanded = false,
  });

  final MozeFollowUpCase item;
  final String workspace;
  final Future<void> Function(MozeFollowUpCase item)? onOpenSource;
  final Future<void> Function()? onCheckSource;
  final bool initiallyExpanded;

  @override
  State<_FollowUpCard> createState() => _FollowUpCardState();
}

class _FollowUpCardState extends State<_FollowUpCard> {
  final _store = MozeAssistant700Store.shared;
  final _islands = MozeV070IslandCoordinator.shared;
  late String _registeredIslandId;
  bool _busy = false;

  String get _islandId => 'followup:${widget.workspace}:${widget.item.id}';
  bool get _expanded => _islands.isActive(_islandId);

  @override
  void initState() {
    super.initState();
    _registeredIslandId = _islandId;
    _islands.register(_registeredIslandId);
    _islands.addListener(_islandChanged);
    if (widget.initiallyExpanded) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _islands.request(_islandId);
      });
    }
  }

  @override
  void didUpdateWidget(covariant _FollowUpCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_registeredIslandId != _islandId) {
      _islands.unregister(_registeredIslandId);
      _registeredIslandId = _islandId;
      _islands.register(_registeredIslandId);
    }
    if (!oldWidget.initiallyExpanded && widget.initiallyExpanded) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _islands.request(_islandId);
      });
    }
  }

  @override
  void dispose() {
    _islands.removeListener(_islandChanged);
    _islands.unregister(_registeredIslandId);
    super.dispose();
  }

  void _islandChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _run(Future<void> Function() action, String success) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
      // Completion, reopen, reschedule, snooze and cancel all change which OS
      // alarms should exist. Re-sync before reporting success.
      final center = MozeV070AssistantCenter.shared;
      await center.syncReminders(widget.workspace, throwOnFailure: true);
      if (mounted) {
        final warning = center.lastReminderError;
        mozeV070Report(
          context,
          warning == null ? success : '$success · $warning',
          error: warning != null,
        );
      }
    } catch (e) {
      if (mounted) {
        mozeV070Report(
          context,
          mozeV070FailureText(
              context, e, mozeV070Label(context, 'Action failed', '操作失败')),
          error: true,
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _nudge() async {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final replyPreference = mozeResolvePreference(
      prefs: MozeAssistant700Store.shared.prefsFor(widget.workspace),
      kind: MozePrefKind.replyStyle,
      workspace: widget.workspace,
      nowMs: nowMs,
      projectId: null,
    );
    final replyStyle = replyPreference.value?.toString();
    final draft = mozeDraftFollowUpNudge(
      widget.item,
      replyStyle: replyStyle,
    );
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: EdgeInsets.fromLTRB(
              20, 4, 20, 20 + MediaQuery.viewInsetsOf(sheetContext).bottom),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                mozeV070Label(context, 'Nudge draft', '催办草稿'),
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 4),
              Text(
                mozeV070Label(
                  context,
                  'Editable draft only. Moze never sends it automatically.',
                  '仅供修改；Moze 不会自动发送。',
                ),
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 10),
              SelectableText(
                draft,
                key: const ValueKey('v070-followup-nudge-text'),
                style: Theme.of(context).textTheme.bodyMedium,
              ),
              const SizedBox(height: 12),
              Wrap(
                alignment: WrapAlignment.end,
                spacing: 8,
                children: [
                  TextButton(
                    onPressed: () => Navigator.pop(sheetContext),
                    child: Text(mozeV070Label(context, 'Close', '关闭')),
                  ),
                  FilledButton.tonalIcon(
                    onPressed: () => mozeV070CopyText(sheetContext, draft),
                    icon: const Icon(Icons.copy_outlined, size: 17),
                    label: Text(mozeV070Label(context, 'Copy draft', '复制草稿')),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _snooze() async {
    final now = DateTime.now();
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 2, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
                child: Text(
                  mozeV070Label(context, 'Temporarily quiet', '临时静音'),
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
                child: Text(
                  mozeV070Label(
                    context,
                    'This only hides or delays reminders. It does not change task progress, permissions or completion evidence, and reminders resume automatically.',
                    '这只隐藏或推迟提醒，不改变任务进度、授权或完成条件；到期后会自动恢复提醒。',
                  ),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
              ListTile(
                key: const ValueKey('v070-followup-snooze-1h'),
                leading: const Icon(Icons.schedule_outlined),
                title: Text(mozeV070Label(context, 'For 1 hour', '1 小时后')),
                onTap: () => Navigator.pop(sheetContext, '1h'),
              ),
              ListTile(
                key: const ValueKey('v070-followup-snooze-3h'),
                leading: const Icon(Icons.schedule_outlined),
                title: Text(mozeV070Label(context, 'For 3 hours', '3 小时后')),
                onTap: () => Navigator.pop(sheetContext, '3h'),
              ),
              ListTile(
                key: const ValueKey('v070-followup-snooze-evening'),
                leading: const Icon(Icons.nights_stay_outlined),
                title: Text(mozeV070Label(context, 'Until 20:00', '到 20:00')),
                onTap: () => Navigator.pop(sheetContext, 'evening'),
              ),
              ListTile(
                key: const ValueKey('v070-followup-snooze-morning'),
                leading: const Icon(Icons.wb_sunny_outlined),
                title: Text(
                  mozeV070Label(context, 'Tomorrow at 09:00', '明天 09:00'),
                ),
                onTap: () => Navigator.pop(sheetContext, 'morning'),
              ),
              ListTile(
                key: const ValueKey('v070-followup-snooze-custom'),
                leading: const Icon(Icons.edit_calendar_outlined),
                title: Text(
                  mozeV070Label(context, 'Choose date & time', '选择日期和时间'),
                ),
                onTap: () => Navigator.pop(sheetContext, 'custom'),
              ),
            ],
          ),
        ),
      ),
    );
    if (choice == null || !mounted) return;
    int? untilMs;
    if (choice == '1h') {
      untilMs = now.add(const Duration(hours: 1)).millisecondsSinceEpoch;
    } else if (choice == '3h') {
      untilMs = now.add(const Duration(hours: 3)).millisecondsSinceEpoch;
    } else if (choice == 'evening') {
      var target = DateTime(now.year, now.month, now.day, 20);
      if (!target.isAfter(now)) {
        target = DateTime(now.year, now.month, now.day + 1, 20);
      }
      untilMs = target.millisecondsSinceEpoch;
    } else if (choice == 'morning') {
      untilMs =
          DateTime(now.year, now.month, now.day + 1, 9).millisecondsSinceEpoch;
    } else if (choice == 'custom') {
      untilMs = await mozeV070PickDateTime(
        context,
        initialMs: now.add(const Duration(hours: 2)).millisecondsSinceEpoch,
        tzOffsetMinutes: DateTime.now().timeZoneOffset.inMinutes,
      );
    }
    if (untilMs == null || !mounted) return;
    if (untilMs <= DateTime.now().millisecondsSinceEpoch) {
      mozeV070Report(
        context,
        mozeV070Label(
          context,
          'Choose a future time to resume reminders.',
          '请选择晚于现在的恢复时间。',
        ),
        error: true,
      );
      return;
    }
    final tz = DateTime.now().timeZoneOffset.inMinutes;
    final dueMs = untilMs;
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(mozeV070Label(context, 'Delay reminders?', '推迟提醒？')),
        content: Text(mozeV070Label(
          context,
          'Only reminders are quiet until ${mozeV070DateTimeText(dueMs, tz)}. The task state, authorization and completion condition stay unchanged, and the reminder returns automatically.',
          '只会把提醒静音到 ${mozeV070DateTimeText(dueMs, tz)}；任务状态、授权和完成条件不变，到期自动恢复提醒。',
        )),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(mozeV070Label(context, 'Cancel', '取消')),
          ),
          FilledButton(
            key: const ValueKey('v070-followup-snooze-confirm'),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(mozeV070Label(context, 'Set quiet period', '确认静音')),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await _run(
      () async {
        await _store.snoozeFollowUp(widget.workspace, widget.item.id, dueMs);
      },
      mozeV070Label(
        context,
        'Reminders quiet until ${mozeV070DateTimeText(dueMs, tz)}',
        '已静音提醒至 ${mozeV070DateTimeText(dueMs, tz)}',
      ),
    );
  }

  Future<void> _reschedule() async {
    final tz = DateTime.now().timeZoneOffset.inMinutes;
    final next = await mozeV070PickDateTime(
      context,
      initialMs: widget.item.dueAtMs,
      tzOffsetMinutes: tz,
    );
    if (next == null || !mounted) return;
    if (next <= DateTime.now().millisecondsSinceEpoch) {
      mozeV070Report(
        context,
        mozeV070Label(
          context,
          'Choose a future reminder time.',
          '请选择晚于现在的提醒时间。',
        ),
        error: true,
      );
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(
          mozeV070Label(context, 'Change reminder time?', '更改提醒时间？'),
        ),
        content: Text(mozeV070Label(
          context,
          '${mozeV070DateTimeText(widget.item.dueAtMs, tz)} → ${mozeV070DateTimeText(next, tz)}\nThis replaces the scheduled reminder. It does not mark the item done or change its completion evidence.',
          '${mozeV070DateTimeText(widget.item.dueAtMs, tz)} → ${mozeV070DateTimeText(next, tz)}\n确认后会替换系统提醒；这不会把事项标记完成，也不会改变完成证据。',
        )),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(mozeV070Label(context, 'Keep old time', '保留原时间')),
          ),
          FilledButton(
            key: const ValueKey('v070-followup-reschedule-confirm'),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(mozeV070Label(context, 'Update reminder', '更新提醒')),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await _run(
      () async {
        await _store.rescheduleFollowUp(widget.workspace, widget.item.id, next);
      },
      mozeV070Label(context, 'Reminder time updated', '提醒时间已更新'),
    );
  }

  Future<void> _editBinding() async {
    final item = widget.item;
    final binding = await showMozeV070FollowUpBindingSheet(
      context,
      initialTitle: item.title,
      initialDeliverable: item.deliverable,
      initialCategory: item.category,
      initialCounterpart: item.counterpartName,
      initialCounterpartAddress: item.counterpartAddress,
      initialAccountId:
          item.counterpartAccountId ?? item.allowedAccounts.firstOrNull,
      initialThreadId:
          item.counterpartThreadId ?? item.allowedThreadIds.firstOrNull,
      initialDeviceId: item.allowedDeviceIds.firstOrNull ??
          ((item.evidenceKind == 'file_received' ||
                  item.evidenceKind == 'device_receipt')
              ? item.evidenceSourceId
              : null),
      initialDeliverableName: item.deliverableName,
      initialDeliverableDigest: item.deliverableDigest,
      initialSourceBotId: item.sourceBotId,
      initialSourceThreadId: item.sourceThreadId,
      initialSourceMessageId: item.sourceMessageId,
      initialDueAtMs: item.dueAtMs,
      initialEvidenceKind: item.evidenceKind,
    );
    if (binding == null || !mounted) return;
    final sourceId = binding.deviceId ?? binding.threadId ?? binding.accountId;
    final keepEnabled =
        binding.activate || item.status != MozeFollowUpStatus.suggested;
    final updated = item.copyWith(
      category: binding.category,
      title: binding.title,
      deliverable: binding.deliverable,
      dueAtMs: binding.dueAtMs,
      counterpartName: binding.counterpartName,
      clearCounterpartName: binding.counterpartName == null,
      counterpartAddress: binding.counterpartAddress,
      clearCounterpartAddress: binding.counterpartAddress == null,
      counterpartAccountId: binding.accountId,
      clearCounterpartAccount: binding.accountId == null,
      counterpartThreadId: binding.threadId,
      clearCounterpartThread: binding.threadId == null,
      sourceBotId: binding.sourceBotId,
      sourceThreadId: binding.sourceThreadId,
      sourceMessageId: binding.sourceMessageId,
      replaceSourceLink: true,
      evidenceKind: binding.evidenceKind,
      evidenceSourceId: sourceId,
      clearEvidenceSource: sourceId == null,
      allowedAccounts:
          binding.accountId == null ? const [] : [binding.accountId!],
      allowedThreadIds:
          binding.threadId == null ? const [] : [binding.threadId!],
      allowedDeviceIds:
          binding.deviceId == null ? const [] : [binding.deviceId!],
      deliverableName: binding.deliverableName,
      clearDeliverableName: binding.deliverableName == null,
      deliverableDigest: binding.deliverableDigest,
      clearDeliverableDigest: binding.deliverableDigest == null,
      status: keepEnabled
          ? MozeFollowUpStatus.active
          : MozeFollowUpStatus.suggested,
      completionReason: '',
      muted: false,
      clearSnooze: true,
    );
    await _run(
      () => _store.upsertCase(widget.workspace, updated),
      mozeV070Label(
        context,
        'Source binding updated; old evidence state was reset',
        '来源绑定已更新，旧证据状态已重置',
      ),
    );
  }

  Future<void> _manualComplete() async {
    final note = TextEditingController();
    var selected =
        widget.item.sourceMessageId != null ? 'original' : 'deliverable';
    final reason = await showDialog<String>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialog) {
          String label(String id) => switch (id) {
                'original' => mozeV070Label(
                    context, 'I checked the original message', '我检查了原消息'),
                'transferred' => mozeV070Label(
                    context,
                    'I checked a confirmation I transferred in',
                    '我检查了转入的确认内容',
                  ),
                _ => mozeV070Label(
                    context,
                    'I checked the delivered item',
                    '我亲自核对了交付物',
                  ),
              };
          return AlertDialog(
            title: Text(
              mozeV070Label(context, 'Record manual evidence', '记录手动证据'),
            ),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(mozeV070Label(
                    context,
                    'Only confirm what you personally verified. This is stored as manual evidence and never claims an external account or assistant reply confirmed it. Completing also cancels later system reminders.',
                    '请只确认你亲自核对过的事实。这会记录为“手动证据”，不会伪称外部账号或助手回复已确认；完成后会同步撤销后续系统提醒。',
                  )),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final id in const [
                        'original',
                        'transferred',
                        'deliverable',
                      ])
                        ChoiceChip(
                          key: ValueKey('v070-followup-manual-source-$id'),
                          selected: selected == id,
                          label: Text(label(id)),
                          onSelected: (_) => setDialog(() => selected = id),
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    key: const ValueKey('v070-followup-manual-note'),
                    controller: note,
                    maxLines: 3,
                    maxLength: 300,
                    decoration: InputDecoration(
                      labelText: mozeV070Label(
                        context,
                        'Confirmation text or note (optional)',
                        '确认原文或备注（可选）',
                      ),
                      helperText: mozeV070Label(
                        context,
                        'Stored only in this local follow-up record.',
                        '只保存在这条本机跟进记录中。',
                      ),
                      border: const OutlineInputBorder(),
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: Text(mozeV070Label(context, 'Cancel', '取消')),
              ),
              FilledButton(
                key: const ValueKey('v070-followup-manual-confirm'),
                onPressed: () {
                  final detail = note.text.trim();
                  Navigator.pop(
                    dialogContext,
                    '${mozeV070Label(context, "Manual evidence", "手动证据")}（${label(selected)}）'
                    '${detail.isEmpty ? "" : "：$detail"}',
                  );
                },
                child: Text(mozeV070Label(
                  context,
                  'Record manual evidence',
                  '记录手动证据',
                )),
              ),
            ],
          );
        },
      ),
    );
    note.dispose();
    if (reason == null || !mounted) return;
    await _run(
      () async {
        await _store.completeFollowUpManually(
          widget.workspace,
          widget.item.id,
          reason: reason,
        );
      },
      mozeV070Label(context, 'Completed with manual evidence', '已按手动证据完成'),
    );
  }

  Future<void> _cancelFollowUp() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(mozeV070Label(context, 'Cancel follow-up?', '取消这条跟进？')),
        content: Text(mozeV070Label(
          context,
          'This cancels later reminders and marks the follow-up cancelled. It keeps the original message, files and history, and you can reopen it later.',
          '这会撤销后续提醒并把跟进标记为已取消；原消息、文件和记录都会保留，之后仍可重新打开。',
        )),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(mozeV070Label(context, 'Keep', '保留')),
          ),
          FilledButton(
            key: const ValueKey('v070-followup-cancel-confirm'),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(mozeV070Label(context, 'Cancel follow-up', '取消跟进')),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await _run(
      () => _store.cancelFollowUp(widget.workspace, widget.item.id),
      mozeV070Label(context, 'Follow-up cancelled', '已取消跟进'),
    );
  }

  Future<void> _endSnooze() async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await _run(
      () async {
        final reopened = await _store.reopenFollowUp(
          widget.workspace,
          widget.item.id,
        );
        if (reopened != null && reopened.dueAtMs <= now) {
          await _store.rescheduleFollowUp(
            widget.workspace,
            widget.item.id,
            now + const Duration(hours: 1).inMilliseconds,
          );
        }
      },
      mozeV070Label(context, 'Reminders resumed', '已恢复提醒'),
    );
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final scheme = Theme.of(context).colorScheme;
    final tz = DateTime.now().timeZoneOffset.inMinutes;
    final bindings = [
      if (item.counterpartAddress != null &&
          item.counterpartAddress!.trim().isNotEmpty)
        '${mozeV070Label(context, "Contact", "联系人")}: ${item.counterpartAddress}',
      if (item.allowedAccounts.isNotEmpty)
        '${mozeV070Label(context, "Account", "账号")}: ${item.allowedAccounts.join(", ")}',
      if (item.allowedThreadIds.isNotEmpty)
        '${mozeV070Label(context, "Thread", "线程")}: ${item.allowedThreadIds.join(", ")}',
      if (item.allowedDeviceIds.isNotEmpty)
        '${mozeV070Label(context, "Device", "设备")}: ${item.allowedDeviceIds.join(", ")}',
    ];
    final open = item.status == MozeFollowUpStatus.active ||
        item.status == MozeFollowUpStatus.newReply ||
        item.status == MozeFollowUpStatus.unknown ||
        item.status == MozeFollowUpStatus.snoozed ||
        item.status == MozeFollowUpStatus.suggested;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: MozeV070IslandSurface(
        tone: item.status == MozeFollowUpStatus.fulfilled
            ? MozeV070IslandTone.subtle
            : MozeV070IslandTone.normal,
        padding: EdgeInsets.zero,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            InkWell(
              onTap: () => _islands.toggle(_islandId),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
                child: Row(children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          item.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.titleSmall,
                        ),
                        const SizedBox(height: 4),
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            MozeV070StatusPill(
                              label: mozeV070FollowUpStatusLabel(
                                  context, item.status),
                              tone: mozeV070FollowUpTone(item.status),
                            ),
                            Text(
                              mozeV070FollowUpCategoryLabel(
                                  context, item.category),
                              style: Theme.of(context)
                                  .textTheme
                                  .labelSmall
                                  ?.copyWith(color: scheme.onSurfaceVariant),
                            ),
                            Text(
                              mozeV070DateTimeText(item.dueAtMs, tz),
                              style: Theme.of(context)
                                  .textTheme
                                  .labelSmall
                                  ?.copyWith(color: scheme.onSurfaceVariant),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  Icon(
                    _expanded
                        ? Icons.expand_less_rounded
                        : Icons.expand_more_rounded,
                    color: scheme.onSurfaceVariant,
                  ),
                ]),
              ),
            ),
            MozeV070InlineBody(
              expanded: _expanded,
              onEscape: () => _islands.close(_islandId),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Divider(
                      height: 1,
                      color: scheme.outlineVariant.withValues(alpha: 0.55),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      item.deliverable,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                    const SizedBox(height: 6),
                    Text(
                      mozeV070Label(
                        context,
                        'Evidence: ${mozeV070EvidenceLabel(context, item.evidenceKind)}',
                        '完成条件：${mozeV070EvidenceLabel(context, item.evidenceKind)}',
                      ),
                      style: Theme.of(context)
                          .textTheme
                          .bodySmall
                          ?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                    if (bindings.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        bindings.join(' · '),
                        style: Theme.of(context)
                            .textTheme
                            .bodySmall
                            ?.copyWith(color: scheme.onSurfaceVariant),
                      ),
                      if (item.category == MozeFollowUpCategory.waitingThem &&
                          item.evidenceKind == 'external_confirmation') ...[
                        const SizedBox(height: 3),
                        Text(
                          mozeV070Label(
                            context,
                            'Only newly received evidence matching this bound account and thread can complete it. If the source is offline or revoked, it stays “still unverified”; not connected never means the other side did not reply.',
                            '只有授权来源中匹配该账号和线程的新证据才能完成；来源离线或撤权时会保持“还无法核实”，不会把未连接当成对方没回。',
                          ),
                          style: Theme.of(context)
                              .textTheme
                              .labelSmall
                              ?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                      ],
                    ] else if (item.category ==
                            MozeFollowUpCategory.waitingThem &&
                        item.evidenceKind == 'external_confirmation') ...[
                      const SizedBox(height: 4),
                      Text(
                        mozeV070Label(
                          context,
                          'No account/thread bound: completion remains unverified.',
                          '尚未绑定具体账号与线程：不会自动判定完成。',
                        ),
                        style: Theme.of(context)
                            .textTheme
                            .bodySmall
                            ?.copyWith(color: scheme.error),
                      ),
                    ],
                    if (item.completionReason != null &&
                        item.completionReason!.trim().isNotEmpty) ...[
                      const SizedBox(height: 5),
                      Text(
                        mozeV070Label(
                          context,
                          'Reason: ${item.completionReason}',
                          '完成依据：${item.completionReason}',
                        ),
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                    if (item.status == MozeFollowUpStatus.snoozed &&
                        item.snoozeUntilMs != null) ...[
                      const SizedBox(height: 4),
                      Text(
                        mozeV070Label(
                          context,
                          'Quiet until ${mozeV070DateTimeText(item.snoozeUntilMs!, tz)}',
                          '静音至 ${mozeV070DateTimeText(item.snoozeUntilMs!, tz)}',
                        ),
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                    if (item.evidenceKind == 'manual') ...[
                      const SizedBox(height: 3),
                      Text(
                        mozeV070Label(
                          context,
                          'Manual evidence never completes from an assistant reply, read receipt or automated message.',
                          '手动证据不会因助手回复、已读或自动消息而自动完成。',
                        ),
                        style: Theme.of(context)
                            .textTheme
                            .labelSmall
                            ?.copyWith(color: scheme.onSurfaceVariant),
                      ),
                    ],
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        if (item.status == MozeFollowUpStatus.suggested)
                          FilledButton(
                            key: ValueKey('v070-followup-enable-${item.id}'),
                            onPressed: _busy
                                ? null
                                : () => _run(
                                      () => _store.upsertCase(
                                        widget.workspace,
                                        item.copyWith(
                                          status: MozeFollowUpStatus.active,
                                          muted: false,
                                          clearSnooze: true,
                                        ),
                                      ),
                                      mozeV070Label(context,
                                          'Follow-up enabled', '已启用跟进'),
                                    ),
                            child: Text(mozeV070Label(context, 'Enable', '启用')),
                          ),
                        if (open) ...[
                          if (widget.onCheckSource != null &&
                              item.status != MozeFollowUpStatus.suggested &&
                              item.category ==
                                  MozeFollowUpCategory.waitingThem &&
                              item.evidenceKind == 'external_confirmation' &&
                              (item.counterpartAccountId != null ||
                                  item.allowedAccounts.isNotEmpty) &&
                              (item.counterpartThreadId != null ||
                                  item.allowedThreadIds.isNotEmpty))
                            OutlinedButton.icon(
                              key: ValueKey(
                                  'v070-followup-check-source-${item.id}'),
                              onPressed: _busy
                                  ? null
                                  : () => unawaited(widget.onCheckSource!()),
                              icon: const Icon(Icons.mark_email_read_outlined,
                                  size: 17),
                              label: Text(mozeV070Label(
                                  context, 'Check source', '立即核对来源')),
                            ),
                          OutlinedButton.icon(
                            key: ValueKey('v070-followup-nudge-${item.id}'),
                            onPressed: _busy ? null : () => unawaited(_nudge()),
                            icon: const Icon(Icons.drafts_outlined, size: 17),
                            label: Text(
                                mozeV070Label(context, 'Nudge draft', '催办草稿')),
                          ),
                          OutlinedButton.icon(
                            key:
                                ValueKey('v070-followup-reschedule-${item.id}'),
                            onPressed:
                                _busy ? null : () => unawaited(_reschedule()),
                            icon: const Icon(Icons.edit_calendar_outlined,
                                size: 17),
                            label: Text(
                                mozeV070Label(context, 'Reschedule', '改期')),
                          ),
                          OutlinedButton.icon(
                            key: ValueKey('v070-followup-binding-${item.id}'),
                            onPressed:
                                _busy ? null : () => unawaited(_editBinding()),
                            icon: const Icon(Icons.link_rounded, size: 17),
                            label: Text(mozeV070Label(
                                context, 'Source binding', '来源绑定')),
                          ),
                          OutlinedButton.icon(
                            key: ValueKey('v070-followup-manual-${item.id}'),
                            onPressed: _busy
                                ? null
                                : () => unawaited(_manualComplete()),
                            icon:
                                const Icon(Icons.fact_check_outlined, size: 17),
                            label: Text(mozeV070Label(
                                context, 'Manual evidence', '手动证据')),
                          ),
                          OutlinedButton(
                            key: ValueKey('v070-followup-snooze-${item.id}'),
                            onPressed:
                                _busy ? null : () => unawaited(_snooze()),
                            child: Text(
                                mozeV070Label(context, 'Snooze…', '临时静音…')),
                          ),
                          if (item.status == MozeFollowUpStatus.snoozed)
                            OutlinedButton(
                              key: ValueKey(
                                  'v070-followup-end-snooze-${item.id}'),
                              onPressed:
                                  _busy ? null : () => unawaited(_endSnooze()),
                              child: Text(mozeV070Label(
                                  context, 'Resume now', '立即恢复提醒')),
                            ),
                          TextButton(
                            key: ValueKey('v070-followup-cancel-${item.id}'),
                            onPressed: _busy
                                ? null
                                : () => unawaited(_cancelFollowUp()),
                            child: Text(mozeV070Label(context, 'Cancel', '取消')),
                          ),
                        ],
                        if (item.status == MozeFollowUpStatus.fulfilled ||
                            item.status == MozeFollowUpStatus.cancelled)
                          OutlinedButton(
                            key: ValueKey('v070-followup-reopen-${item.id}'),
                            onPressed: _busy
                                ? null
                                : () => _run(
                                      () => _store.reopenFollowUp(
                                          widget.workspace, item.id),
                                      mozeV070Label(context,
                                          'Follow-up reopened', '已重新打开跟进'),
                                    ),
                            child:
                                Text(mozeV070Label(context, 'Reopen', '重新打开')),
                          ),
                        if (widget.onOpenSource != null &&
                            (item.sourceThreadId != null ||
                                item.sourceMessageId != null))
                          TextButton.icon(
                            key: ValueKey('v070-followup-source-${item.id}'),
                            onPressed: _busy
                                ? null
                                : () => unawaited(widget.onOpenSource!(item)),
                            icon:
                                const Icon(Icons.north_west_rounded, size: 17),
                            label: Text(mozeV070Label(
                                context, 'Original message', '回到原消息')),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

String mozeV070DeriveFollowUpTitle(String text) {
  final clean = text
      .replaceAll(RegExp(r'\s+'), ' ')
      .replaceAll(RegExp(r'^[“"「\s]+|[”"」\s]+$'), '')
      .trim();
  if (clean.isEmpty) return '跟进这件事';
  return clean.length <= 34 ? clean : '${clean.substring(0, 34)}…';
}

MozeFollowUpCategory mozeV070InferFollowUpCategory(String text) {
  if (RegExp(r'等.+?(文件|回执|到达|结果|完成|任务|设备)|没收到|未收到|回执|文件到').hasMatch(text)) {
    return MozeFollowUpCategory.waitingDeviceOrRun;
  }
  if (RegExp(r'我(会|答应|负责|来|要)|我欠|答应.+?(给|交|发)').hasMatch(text)) {
    return MozeFollowUpCategory.oweThem;
  }
  return MozeFollowUpCategory.waitingThem;
}

String? mozeV070InferCounterpart(String text) {
  final m = RegExp(r'(供应商|客户|对方|老板|老师|医生|同事|快递员|物业|房东|HR)').firstMatch(text);
  return m?.group(1);
}

/// Opens the follow-up dialog for one chat message. It only writes a local
/// follow-up after explicit confirmation and never posts into the chat.
Future<MozeFollowUpCase?> openMozeV070FollowUpForMessage(
  BuildContext context, {
  required String workspace,
  String? botId,
  String? threadId,
  String? messageId,
  required String text,
  int? receivedAtMs,
  int? tzOffsetMinutes,
}) async {
  final store = MozeAssistant700Store.shared;
  await store.ensureLoaded(workspace);
  final stableKey = mozeSha256Hex(
    '$workspace|${threadId ?? ""}|${messageId ?? ""}|${text.trim()}',
  ).substring(0, 16);
  final caseId = 'case_msg_$stableKey';
  final existing = store
      .casesFor(workspace)
      .where((c) =>
          c.id == caseId || c.sourceMessageId == messageId && messageId != null)
      .firstOrNull;
  if (existing != null) {
    if (context.mounted) {
      await Navigator.of(context).push<void>(MaterialPageRoute(
        builder: (_) => MozeV070FollowUpsPage(
          workspaceScope: workspace,
          focusCaseId: existing.id,
          onOpenSource: (item) async {
            if (Navigator.of(context).canPop()) {
              Navigator.of(context).pop();
            }
          },
        ),
      ));
    }
    return existing;
  }
  final now = receivedAtMs ?? DateTime.now().millisecondsSinceEpoch;
  final tz = tzOffsetMinutes ?? DateTime.now().timeZoneOffset.inMinutes;
  final category = mozeV070InferFollowUpCategory(text);
  final parse = mozeParseActionDraftSegment(
    text,
    workspace: workspace,
    receivedAtMs: now,
    tzOffsetMinutes: tz,
  );
  if (!context.mounted) return null;
  final binding = await showMozeV070FollowUpBindingSheet(
    context,
    initialTitle: mozeV070DeriveFollowUpTitle(text),
    initialDeliverable: parse?.bringItems.firstOrNull ??
        (text.length <= 80 ? text : '${text.substring(0, 80)}…'),
    initialCategory: category,
    initialCounterpart: parse?.counterpart ?? mozeV070InferCounterpart(text),
    initialThreadId: '',
    initialSourceBotId: botId,
    initialSourceThreadId: threadId,
    initialSourceMessageId: messageId,
    initialDueAtMs:
        parse?.followUpAtMs ?? parse?.deadlineAtMs ?? parse?.startAtMs,
    initialEvidenceKind: category == MozeFollowUpCategory.waitingDeviceOrRun
        ? 'manual'
        : 'manual',
  );
  if (binding == null) return null;
  final item = MozeFollowUpCase(
    id: caseId,
    workspace: workspace,
    category: binding.category,
    title: binding.title,
    deliverable: binding.deliverable,
    deliverableName: binding.deliverableName,
    deliverableDigest: binding.deliverableDigest,
    dueAtMs: binding.dueAtMs,
    createdAtMs: now,
    counterpartName: binding.counterpartName,
    counterpartAddress: binding.counterpartAddress,
    counterpartAccountId: binding.accountId,
    counterpartThreadId: binding.threadId,
    sourceBotId: binding.sourceBotId,
    sourceThreadId: binding.sourceThreadId,
    sourceMessageId: binding.sourceMessageId,
    evidenceKind: binding.evidenceKind,
    evidenceSourceId: binding.deviceId ?? binding.threadId ?? binding.accountId,
    status: binding.activate
        ? MozeFollowUpStatus.active
        : MozeFollowUpStatus.suggested,
    allowedAccounts:
        binding.accountId == null ? const [] : [binding.accountId!],
    allowedThreadIds: binding.threadId == null ? const [] : [binding.threadId!],
    allowedDeviceIds: binding.deviceId == null ? const [] : [binding.deviceId!],
  );
  try {
    await store.upsertCase(workspace, item);
    if (context.mounted) {
      mozeV070Report(
        context,
        binding.activate
            ? mozeV070Label(context, 'Following this message', '已跟进这条消息')
            : mozeV070Label(context, 'Saved as a suggestion', '已保存为跟进建议'),
      );
    }
    return item;
  } catch (e) {
    if (context.mounted) {
      mozeV070Report(
        context,
        mozeV070FailureText(
            context, e, mozeV070Label(context, 'Could not save', '保存失败')),
        error: true,
      );
    }
    return null;
  }
}
