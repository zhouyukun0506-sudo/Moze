import 'package:material_ui/material_ui.dart';

import '../../core/moze_bridge.dart';
import '../../widgets/moze_product_components.dart';
import 'followup_reminders.dart';
import 'source_ref.dart';

/// UI 10: Subtle left time indicator + floating pill that hides on scroll.
class MozeReminderArrivalBadge extends StatelessWidget {
  const MozeReminderArrivalBadge({
    super.key,
    required this.reminder,
    required this.onComplete,
    required this.onSnoozeOneHour,
    required this.onDismiss,
  });

  final MozeFollowUpReminder reminder;
  final VoidCallback onComplete;
  final VoidCallback onSnoozeOneHour;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final active = MozeStyle.color(context, MozeTone.active);
    return Container(
      margin: const EdgeInsets.fromLTRB(
        MozeStyle.gutter,
        8,
        MozeStyle.gutter,
        4,
      ),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(12),
        border: Border(left: BorderSide(color: active, width: 3)),
      ),
      child: Row(
        children: [
          Icon(Icons.alarm_on_rounded, size: 18, color: active),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  mozeT(context, 'Arrived from reminder', '提醒来自这里'),
                  style: MozeStyle.metadata(context),
                ),
                Text(
                  reminder.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                ),
              ],
            ),
          ),
          TextButton(
            onPressed: onComplete,
            child: Text(mozeT(context, 'Done', '完成')),
          ),
          TextButton(
            onPressed: onSnoozeOneHour,
            child: Text(mozeT(context, '+1h', '延后1h')),
          ),
          IconButton(
            tooltip: mozeT(context, 'Dismiss', '收起'),
            icon: const Icon(Icons.close_rounded, size: 18),
            onPressed: onDismiss,
          ),
        ],
      ),
    );
  }
}

/// F6: Quick reminder creation sheet (1 hour / tomorrow 9am / custom + cancel-if-replied).
class MozeSetReminderSheet extends StatefulWidget {
  const MozeSetReminderSheet({
    super.key,
    required this.store,
    required this.workspace,
    required this.deviceId,
    required this.targetKind,
    required this.source,
    required this.defaultTitle,
  });

  final MozeFollowUpReminderStore store;
  final String workspace;
  final String deviceId;
  final MozeReminderTargetKind targetKind;
  final MozeSourceRef source;
  final String defaultTitle;

  @override
  State<MozeSetReminderSheet> createState() => _MozeSetReminderSheetState();
}

class _MozeSetReminderSheetState extends State<MozeSetReminderSheet> {
  late final TextEditingController _titleController;
  String _preset = '1h';
  late DateTime _customDue;
  bool _cancelIfReplied = false;
  bool _submitting = false;

  @override
  void initState() {
    super.initState();
    _titleController = TextEditingController(text: widget.defaultTitle);
    _customDue = DateTime.now().add(const Duration(hours: 2));
  }

  @override
  void dispose() {
    _titleController.dispose();
    super.dispose();
  }

  DateTime _resolvedDue() {
    if (_preset == 'custom') return _customDue;
    return DateTime.fromMillisecondsSinceEpoch(
      MozeFollowUpReminderStore.presetDueMs(_preset, DateTime.now()),
    );
  }

  Future<void> _pickCustomDateTime() async {
    final now = DateTime.now();
    final pickedDate = await showDatePicker(
      context: context,
      initialDate: _customDue.isAfter(now) ? _customDue : now,
      firstDate: now,
      lastDate: now.add(const Duration(days: 365)),
    );
    if (pickedDate == null || !mounted) return;
    final pickedTime = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(_customDue),
    );
    if (pickedTime == null || !mounted) return;
    setState(() {
      _preset = 'custom';
      _customDue = DateTime(
        pickedDate.year,
        pickedDate.month,
        pickedDate.day,
        pickedTime.hour,
        pickedTime.minute,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final due = _resolvedDue();
    return Padding(
      padding: EdgeInsets.fromLTRB(
        MozeStyle.gutter,
        8,
        MozeStyle.gutter,
        MediaQuery.viewInsetsOf(context).bottom + MozeStyle.gutter,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            mozeT(context, 'Remind me to follow up', '设置稍后提醒'),
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: MozeStyle.gap),
          TextField(
            controller: _titleController,
            decoration: InputDecoration(
              labelText: mozeT(context, 'Reminder note', '提醒标题'),
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: MozeStyle.inset),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              ChoiceChip(
                label: Text(mozeT(context, 'In 1 hour', '1 小时后')),
                selected: _preset == '1h',
                onSelected: (_) => setState(() => _preset = '1h'),
              ),
              ChoiceChip(
                label: Text(mozeT(context, 'Tomorrow 09:00', '明早 9:00')),
                selected: _preset == 'tomorrow9',
                onSelected: (_) => setState(() => _preset = 'tomorrow9'),
              ),
              ChoiceChip(
                label: Text(mozeT(context, 'Custom…', '自定义时间…')),
                selected: _preset == 'custom',
                onSelected: (_) => _pickCustomDateTime(),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            mozeT(
              context,
              'Scheduled for ${due.year}-${due.month.toString().padLeft(2, '0')}-${due.day.toString().padLeft(2, '0')} ${due.hour.toString().padLeft(2, '0')}:${due.minute.toString().padLeft(2, '0')}',
              '将于 ${due.year}-${due.month.toString().padLeft(2, '0')}-${due.day.toString().padLeft(2, '0')} ${due.hour.toString().padLeft(2, '0')}:${due.minute.toString().padLeft(2, '0')} 提醒',
            ),
            style: MozeStyle.metadata(context),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(
              mozeT(context, 'Cancel if assistant already replied', '若已收到后续回复则自动取消'),
            ),
            value: _cancelIfReplied,
            onChanged: (v) => setState(() => _cancelIfReplied = v),
          ),
          if (!widget.store.systemNotificationGranted)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: MozeStatusLabel(
                mozeT(
                  context,
                  'System notifications off — reminder stays visible in Attention Center',
                  '系统通知权限未开启，仍会在“需要我处理”保留提醒',
                ),
                tone: MozeTone.attention,
              ),
            ),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(
                onPressed: _submitting ? null : () => Navigator.of(context).pop(),
                child: Text(mozeT(context, 'Cancel', '取消')),
              ),
              const SizedBox(width: 8),
              FilledButton.icon(
                onPressed: _submitting
                    ? null
                    : () async {
                        setState(() => _submitting = true);
                        final created = await widget.store.createReminder(
                          workspace: widget.workspace,
                          deviceId: widget.deviceId,
                          targetKind: widget.targetKind,
                          source: widget.source,
                          title: _titleController.text.trim(),
                          dueAtMs: due.millisecondsSinceEpoch,
                          cancelIfReplied: _cancelIfReplied,
                        );
                        if (context.mounted) {
                          Navigator.of(context).pop(created);
                        }
                      },
                icon: const Icon(Icons.notifications_active_outlined, size: 18),
                label: Text(mozeT(context, 'Save reminder', '保存提醒')),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// F6: Grouped Overdue / Today / Upcoming reminder section for Attention Center & Calendar.
class MozeReminderListSection extends StatelessWidget {
  const MozeReminderListSection({
    super.key,
    required this.store,
    required this.onOpenReminder,
    this.includeFuture = true,
    this.includeResolved = true,
  });

  final MozeFollowUpReminderStore store;
  final ValueChanged<MozeFollowUpReminder> onOpenReminder;
  final bool includeFuture;
  final bool includeResolved;

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final overdue = store.pendingInBucket(MozeReminderBucket.overdue, now: now);
    final today = store.pendingInBucket(MozeReminderBucket.today, now: now);
    final upcoming = includeFuture
        ? store.pendingInBucket(MozeReminderBucket.upcoming, now: now)
        : const <MozeFollowUpReminder>[];
    final resolved = includeResolved
        ? store.all
            .where((r) => r.status != MozeReminderStatus.pending)
            .toList(growable: false)
        : const <MozeFollowUpReminder>[];

    if (overdue.isEmpty && today.isEmpty && upcoming.isEmpty && resolved.isEmpty) {
      return const SizedBox.shrink();
    }

    Widget group(
      String title,
      List<MozeFollowUpReminder> items,
      MozeTone tone,
    ) {
      if (items.isEmpty) return const SizedBox.shrink();
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 8, bottom: 4),
            child: MozeSectionHeader(title),
          ),
          for (final item in items)
            ListTile(
              minTileHeight: MozeStyle.touchTarget,
              contentPadding: EdgeInsets.zero,
              leading: Icon(
                Icons.alarm_rounded,
                color: MozeStyle.color(context, tone),
              ),
              title: Text(
                item.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                _formatDue(item.dueAtMs),
                style: MozeStyle.metadata(context),
              ),
              trailing: Wrap(
                spacing: 2,
                children: [
                  IconButton(
                    tooltip: mozeT(context, 'Reschedule', '改期'),
                    icon: const Icon(Icons.edit_calendar_outlined, size: 18),
                    onPressed: () => _pickReschedule(context, item),
                  ),
                  IconButton(
                    tooltip: mozeT(context, 'Snooze 1h', '延后 1 小时'),
                    icon: const Icon(Icons.snooze_rounded, size: 18),
                    onPressed: () =>
                        store.snooze(item.reminderId, const Duration(hours: 1)),
                  ),
                  IconButton(
                    tooltip: mozeT(context, 'Mark done', '完成'),
                    icon: const Icon(Icons.check_circle_outline_rounded, size: 18),
                    onPressed: () => store.complete(item.reminderId),
                  ),
                  IconButton(
                    tooltip: mozeT(context, 'Cancel reminder', '取消提醒'),
                    icon: const Icon(Icons.close_rounded, size: 18),
                    onPressed: () => store.cancel(item.reminderId),
                  ),
                ],
              ),
              onTap: () => onOpenReminder(item),
            ),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        group(mozeT(context, 'Due now', '已到点'), overdue, MozeTone.attention),
        group(mozeT(context, 'Later today', '今天'), today, MozeTone.active),
        group(mozeT(context, 'Upcoming', '以后'), upcoming, MozeTone.neutral),
        if (resolved.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.only(top: 10, bottom: 4),
            child: MozeSectionHeader(
              mozeT(context, 'Done / Cancelled', '已完成 / 已取消'),
            ),
          ),
          for (final item in resolved.take(10))
            ListTile(
              minTileHeight: MozeStyle.touchTarget,
              contentPadding: EdgeInsets.zero,
              leading: Icon(
                item.status == MozeReminderStatus.completed
                    ? Icons.check_circle_rounded
                    : Icons.cancel_outlined,
                color: MozeStyle.color(context, MozeTone.neutral),
              ),
              title: Text(
                item.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                '${item.status == MozeReminderStatus.completed ? mozeT(context, 'Done', '已完成') : mozeT(context, 'Cancelled', '已取消')} · ${_formatDue(item.dueAtMs)}',
                style: MozeStyle.metadata(context),
              ),
              trailing: TextButton.icon(
                onPressed: () => store.reopen(item.reminderId),
                icon: const Icon(Icons.replay_rounded, size: 16),
                label: Text(mozeT(context, 'Reopen', '重开')),
              ),
              onTap: () => onOpenReminder(item),
            ),
        ],
      ],
    );
  }

  Future<void> _pickReschedule(
    BuildContext context,
    MozeFollowUpReminder item,
  ) async {
    final now = DateTime.now();
    final date = await showDatePicker(
      context: context,
      initialDate: DateTime.fromMillisecondsSinceEpoch(item.dueAtMs).isAfter(now)
          ? DateTime.fromMillisecondsSinceEpoch(item.dueAtMs)
          : now,
      firstDate: now,
      lastDate: now.add(const Duration(days: 365)),
    );
    if (date == null || !context.mounted) return;
    final tod = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(
        DateTime.fromMillisecondsSinceEpoch(item.dueAtMs),
      ),
    );
    if (tod == null) return;
    final next = DateTime(date.year, date.month, date.day, tod.hour, tod.minute);
    await store.reschedule(item.reminderId, next.millisecondsSinceEpoch);
  }

  String _formatDue(int ms) {
    final dt = DateTime.fromMillisecondsSinceEpoch(ms);
    return '${dt.month}/${dt.day} ${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
  }
}
