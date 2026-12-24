part of 'productivity_501.dart';

int? _count501(Object? value) => value is int && value >= 0 ? value : null;

DateTime? _time501(Object? value) {
  if (value is! int || value <= 0 || value > 253402300799999) return null;
  return DateTime.fromMillisecondsSinceEpoch(value);
}

String _clock501(BuildContext context, DateTime date) =>
    MaterialLocalizations.of(context).formatTimeOfDay(
        TimeOfDay.fromDateTime(date),
        alwaysUse24HourFormat: true);

String _duration501(BuildContext context, int? ms) {
  if (ms == null) return _word(context, 'Not reported', '未记录');
  if (ms < 1000) return '$ms ms';
  if (ms < 60000) return '${(ms / 1000).toStringAsFixed(1)} s';
  return '${ms ~/ 60000} min ${ms ~/ 1000 % 60} s';
}

/// A reused thread may contain many runs. Only classify roots for one
/// dedicated task that the current conversation index explicitly binds to
/// the run. Never infer a run from a time window, title, or a bot name.
List<MozeDataRow> mozeLinkedUsage(MozeDataRow snapshot,
    List<MozeDataRow> conversations, List<MozeDataRow> rows) {
  final runs = _records501(snapshot['runs']);
  final routines = _records501(snapshot['routines']);
  final bound = <String, String>{};
  final keys = RegExp(r'^[a-zA-Z0-9_-]{1,160}$');
  for (final task in conversations) {
    final thread = task['threadId'], id = task['routineRunId'];
    if (thread is! String ||
        !keys.hasMatch(thread) ||
        id is! String ||
        !keys.hasMatch(id) ||
        task['ownerKind'] != 'bot' ||
        task['botId'] is! String ||
        task['botId'] == '' ||
        task['groupId'] != null && task['groupId'] != '' ||
        conversations.where((e) => e['threadId'] == thread).length != 1) {
      continue;
    }
    final matching = runs.where((r) => r['threadId'] == thread).toList();
    if (matching.length != 1 ||
        matching.single['id'] != id ||
        runs.where((r) => r['id'] == id).length != 1) {
      continue;
    }
    final current =
        routines.where((r) => r['id'] == matching.single['routineId']).toList();
    if (current.length != 1 ||
        current.single['sameConversation'] == true ||
        current.single['botId'] != task['botId']) {
      continue;
    }
    bound[thread] = id;
  }
  final result = <MozeDataRow>[];
  for (final row in rows) {
    final id = row['id'];
    if (row['source'] != 'routine' || id is! String) continue;
    final parts = id.split('~');
    if (parts.length != 2 ||
        parts.first == 'row' ||
        !keys.hasMatch(parts.last)) {
      continue;
    }
    final run = bound[parts.first];
    if (run != null) result.add({...row, 'routineRunId': run});
  }
  return result;
}

/// Usage roots include dependent work. Sum top-level roots only and only
/// when the ledger declares the exact originating run. Calendar proximity,
/// matching titles and reused threads do not establish billing provenance.
class MozeRunMeasure {
  const MozeRunMeasure(
      {this.durationMs,
      this.tokens,
      this.input,
      this.output,
      this.partial = false,
      this.roots = 0});
  final int? durationMs, tokens, input, output;
  final bool partial;
  final int roots;
}

MozeRunMeasure mozeMeasureRun(MozeDataRow run, Iterable<MozeDataRow> ledger,
    {bool exhausted = true}) {
  final start = _time501(run['startedAt']);
  final end = _time501(run['finishedAt']);
  final duration = start != null && end != null && !end.isBefore(start)
      ? end.difference(start).inMilliseconds
      : null;
  final id = run['id'];
  if (id is! String || id.isEmpty) return MozeRunMeasure(durationMs: duration);
  final seen = <String>{};
  var incomplete = !exhausted;
  int? tokens, input, output;
  for (final row in ledger) {
    final root = row['id'];
    if (row['source'] != 'routine' ||
        row['routineRunId'] != id ||
        root is! String ||
        root.isEmpty ||
        !seen.add(root)) {
      continue;
    }
    final status = row['usageStatus'];
    if (status != 'complete' || row['running'] == true) incomplete = true;
    if (status != 'complete' && status != 'partial') continue;
    final total = _count501(row['tokens']);
    final i = _count501(row['input']);
    final o = _count501(row['output']);
    if (total == null || i == null || o == null || i + o != total) {
      incomplete = true;
      continue;
    }
    tokens = (tokens ?? 0) + total;
    input = (input ?? 0) + i;
    output = (output ?? 0) + o;
  }
  return MozeRunMeasure(
      durationMs: duration,
      tokens: tokens,
      input: input,
      output: output,
      partial: incomplete && tokens != null,
      roots: seen.length);
}

class MozeRunEntry {
  const MozeRunEntry(this.date, this.title, this.row, {this.next = false});
  final DateTime date;
  final String title;
  final MozeDataRow row;
  final bool next;
}

List<MozeRunEntry> mozeRunEntries(MozeDataRow snapshot) {
  final entries = <MozeRunEntry>[];
  final names = <String, String>{};
  for (final routine in _records501(snapshot['routines'])) {
    final title = routine['name'];
    final id = routine['id'];
    if (title is! String || id is! String || id.isEmpty || title.isEmpty) {
      continue;
    }
    names[id] = title;
    final next = _time501(routine['nextAt']);
    if (routine['enabled'] == true && next != null) {
      entries.add(MozeRunEntry(next, title, routine, next: true));
    }
  }
  for (final run in _records501(snapshot['runs'])) {
    final date = _time501(run['startedAt']) ??
        _time501(run['scheduledFor']) ??
        _time501(run['finishedAt']);
    if (date == null) continue;
    final label = run['routineName'];
    final title = label is String && label.trim().isNotEmpty
        ? label
        : names[run['routineId']] ?? '—';
    entries.add(MozeRunEntry(date, title, run));
  }
  entries.sort((a, b) => a.date.compareTo(b.date));
  return entries;
}

Future<void> openMozeRunCalendar(BuildContext context, MozeDataRow snapshot,
    Future<void> Function(MozeDataRow) openThread) async {
  final ticket = await WorkspaceScope.capture();
  if (!context.mounted) return;
  if (ticket == null) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(_word(context, 'Workspace changed. Reopen the calendar.',
            '工作区已切换，请重新打开日历。'))));
    return;
  }
  final result = await Navigator.of(context).push<MozeDataRow>(
      MaterialPageRoute(
          builder: (_) =>
              MozeRunCalendar(snapshot: snapshot, workspace: ticket)));
  if (result != null &&
      context.mounted &&
      await ticket.verify() &&
      context.mounted) {
    await openThread(result);
  }
}

class MozeRunCalendar extends StatefulWidget {
  const MozeRunCalendar(
      {required this.snapshot, required this.workspace, super.key});
  final MozeDataRow snapshot;
  final WorkspaceTicket workspace;
  @override
  State<MozeRunCalendar> createState() => _MozeRunCalendarState();
}

class _MozeRunCalendarState extends State<MozeRunCalendar> {
  late final List<MozeRunEntry> _entries = mozeRunEntries(widget.snapshot);
  late DateTime _selected;
  final _ledger = <MozeDataRow>[];
  late bool _loading;
  bool _unavailable = false;
  int? _next = 0;
  bool _expired = false;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _selected = DateUtils.dateOnly(now);
    if (_entries.isNotEmpty &&
        !_entries.any((e) => DateUtils.isSameDay(e.date, now))) {
      _selected = DateUtils.dateOnly(_entries
          .reduce((a, b) =>
              a.date.difference(now).abs() < b.date.difference(now).abs()
                  ? a
                  : b)
          .date);
    }
    _loading = false;
    // The usage bridge on Android belongs to this device. Never pair a Mac
    // run with locally retained usage, even when the identifiers happen to match.
    if (widget.workspace.isLocal && _entries.any((entry) => !entry.next)) {
      unawaited(_load());
    }
  }

  Future<void> _load() async {
    final offset = _next;
    if (_loading || offset == null || !widget.workspace.isLocal) return;
    setState(() {
      _loading = true;
      _unavailable = false;
    });
    try {
      if (!await widget.workspace.verify()) {
        _expired = true;
        return;
      }
      if (!mounted) return;
      final inbox = await _frontend501.invokeMapMethod<String, Object?>(
          'getSurfaceSnapshot',
          {'surface': 'inbox'}).timeout(const Duration(seconds: 20));
      if (!await widget.workspace.verify()) {
        _expired = true;
        return;
      }
      if (!mounted) return;
      if (inbox == null ||
          inbox['error'] != null ||
          inbox['conversations'] is! List) {
        throw const FormatException('missing_conversation_index');
      }
      final page = await _frontend501.invokeMapMethod<String, Object?>(
          'getUsageTraces',
          {'days': 30, 'offset': offset}).timeout(const Duration(seconds: 30));
      if (!mounted) return;
      if (!await widget.workspace.verify()) {
        _expired = true;
        return;
      }
      if (page == null || page['roots'] is! List) {
        throw const FormatException('usage_page');
      }
      final next = page['next'];
      if (next != null && (next is! int || next <= offset)) {
        throw const FormatException('usage_cursor');
      }
      _ledger.addAll(mozeLinkedUsage(widget.snapshot,
          _records501(inbox['conversations']), _records501(page['roots'])));
      _next = next as int?;
    } catch (_) {
      _unavailable = true;
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  String _t(String en, String zh) => _word(context, en, zh);

  void _month(int delta) {
    final next = DateTime(_selected.year, _selected.month + delta);
    if (next.year < 1 || next.year > 9999) return;
    setState(() {
      _selected = _entries
              .where((e) => DateUtils.isSameMonth(e.date, next))
              .map((e) => DateUtils.dateOnly(e.date))
              .firstOrNull ??
          next;
    });
  }

  Widget _monthView(BuildContext context) {
    final material = MaterialLocalizations.of(context);
    final scheme = Theme.of(context).colorScheme;
    final month = DateTime(_selected.year, _selected.month);
    final offset = DateUtils.firstDayOffset(month.year, month.month, material);
    final days = DateUtils.getDaysInMonth(month.year, month.month);
    final marks = <int>{
      for (final e in _entries)
        if (DateUtils.isSameMonth(e.date, month)) e.date.day
    };
    final today = DateTime.now();
    final font = MediaQuery.textScalerOf(context).scale(14);
    final cell = (font * 2.1).clamp(44.0, 100.0).toDouble();
    return Column(mainAxisSize: MainAxisSize.min, children: [
      Row(children: [
        IconButton(
            tooltip: material.previousMonthTooltip,
            icon: const AppIcon(Icons.chevron_left),
            onPressed: () => _month(-1)),
        Expanded(
            child: Text(material.formatMonthYear(month),
                textAlign: TextAlign.center, style: MozeStyle.title(context))),
        IconButton(
            tooltip: material.nextMonthTooltip,
            icon: const AppIcon(Icons.chevron_right),
            onPressed: () => _month(1)),
      ]),
      LayoutBuilder(builder: (context, box) {
        // A 320 dp screen has exactly seven 44 dp targets after the compact
        // inset. Two-digit dates need a taller, not wider, cell at 200%.
        final minimum = (font * 1.55).clamp(44.0, 140.0) * 7;
        final width = box.maxWidth < minimum ? minimum : box.maxWidth;
        // A CircleBorder inscribes the shorter side; hanging the mark on
        // the outer box put it outside the selected circle at large scale.
        final markInset = 4.0 + (cell - width / 7).clamp(0.0, cell) / 2;
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: SizedBox(
              width: width,
              child: Wrap(children: [
                for (int i = 0; i < 7; i++)
                  SizedBox(
                      width: width / 7 - .001,
                      height: cell * .83,
                      child: Center(
                          child: Text(
                              material.narrowWeekdays[
                                  (material.firstDayOfWeekIndex + i) % 7],
                              style: MozeStyle.metadata(context)))),
                for (int i = 0; i < offset; i++)
                  SizedBox(width: width / 7 - .001, height: cell),
                for (int d = 1; d <= days; d++)
                  Builder(builder: (context) {
                    final time = DateTime(month.year, month.month, d);
                    final selected = DateUtils.isSameDay(_selected, time);
                    final color = selected
                        ? scheme.onPrimary
                        : DateUtils.isSameDay(today, time)
                            ? scheme.primary
                            : scheme.onSurface;
                    return SizedBox(
                        width: width / 7 - .001,
                        height: cell,
                        child: Semantics(
                            button: true,
                            selected: selected,
                            excludeSemantics: true,
                            label: material.formatFullDate(time) +
                                (marks.contains(d) ? _t(', runs', '，有任务') : ''),
                            onTap: () => setState(() => _selected = time),
                            child: Material(
                                color: selected
                                    ? scheme.primary
                                    : Colors.transparent,
                                animationDuration:
                                    MediaQuery.disableAnimationsOf(context)
                                        ? Duration.zero
                                        : MozeMotion.enter,
                                shape: const CircleBorder(),
                                child: InkWell(
                                    customBorder: const CircleBorder(),
                                    onTap: () =>
                                        setState(() => _selected = time),
                                    child: Stack(
                                        alignment: Alignment.center,
                                        children: [
                                          Text('$d',
                                              style: TextStyle(
                                                  color: color,
                                                  fontSize: 14,
                                                  fontFeatures: const [
                                                    FontFeature.tabularFigures()
                                                  ],
                                                  fontWeight: selected || marks.contains(d)
                                                      ? FontWeight.w600
                                                      : FontWeight.w400)),
                                          if (marks.contains(d))
                                            Positioned(
                                                bottom: markInset,
                                                child: DecoratedBox(
                                                    decoration: BoxDecoration(
                                                        shape: BoxShape.circle,
                                                        color: selected
                                                            ? color
                                                            : scheme.primary),
                                                    child:
                                                        const SizedBox.square(
                                                            dimension: 4))),
                                        ])))));
                  }),
              ])),
        );
      }),
    ]);
  }

  Future<void> _details(MozeRunEntry entry) async {
    final valid = await widget.workspace.verify();
    if (!mounted) return;
    if (!valid) {
      setState(() => _expired = true);
      return;
    }
    final run = entry.row;
    final measure = mozeMeasureRun(run, _ledger, exhausted: _next == null);
    final end = _time501(run['finishedAt']);
    final start = _time501(run['startedAt']);
    final material = MaterialLocalizations.of(context);
    String stamp(DateTime? d) => d == null
        ? '—'
        : '${material.formatMediumDate(d)}  ${_clock501(context, d)}';
    final hasUsage = measure.tokens != null;
    final question = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      constraints: BoxConstraints(
          maxWidth: 520, maxHeight: MediaQuery.sizeOf(context).height * .82),
      sheetAnimationStyle: MozeMotion.sheetStyle(context),
      builder: (context) {
        final colors = Theme.of(context).colorScheme;
        Widget line(String title, String value, {Color? dot}) => Padding(
            padding: const EdgeInsets.symmetric(vertical: MozeStyle.gap),
            child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: MozeStyle.inset,
                runSpacing: 4,
                children: [
                  if (dot == null)
                    Text(title, style: MozeStyle.metadata(context))
                  else
                    Row(mainAxisSize: MainAxisSize.min, children: [
                      DecoratedBox(
                          decoration:
                              BoxDecoration(shape: BoxShape.circle, color: dot),
                          child: const SizedBox.square(dimension: 8)),
                      const SizedBox(width: MozeStyle.gap),
                      Flexible(
                          child:
                              Text(title, style: MozeStyle.metadata(context))),
                    ]),
                  MozeSelectableText(value,
                      style: MozeStyle.time(context).copyWith(
                          fontWeight: FontWeight.w600,
                          color: colors.onSurface,
                          fontSize: 15)),
                ]));
        return SafeArea(
            child: ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
                children: [
              Text(entry.title, style: MozeStyle.title(context)),
              if (entry.next)
                line(_t('Next run', '下次运行'), stamp(entry.date))
              else ...[
                line(_t('Status', '状态'), _status(entry)),
                line(_t('Started', '开始'), stamp(start)),
                line(_t('Finished', '结束'), stamp(end)),
                line(_t('Elapsed', '耗时'),
                    _duration501(context, measure.durationMs)),
                MozeStyle.divider(context),
                line(
                    measure.partial
                        ? _t('Tokens · partial', 'Token · 部分记录')
                        : 'Token',
                    hasUsage ? '${measure.tokens}' : _t('Not reported', '未记录')),
                if (hasUsage) ...[
                  MozeRunTokenBar(
                      input: measure.input!, output: measure.output!),
                  line(_t('Input', '输入'), '${measure.input}',
                      dot: colors.primary),
                  line(_t('Output', '输出'), '${measure.output}',
                      dot: colors.tertiary),
                ] else
                  Text(
                      widget.workspace.isLocal
                          ? _t(
                              'Only entries linked to this run in the last 30 days count.',
                              '仅统计近 30 天内明确关联本次运行的记录。')
                          : _t('Open on the source Mac for usage.',
                              '请在来源 Mac 查看用量。'),
                      style: MozeStyle.metadata(context)),
                if (run['threadId'] is String &&
                    (run['threadId'] as String).isNotEmpty)
                  Padding(
                      padding: const EdgeInsets.only(top: 16),
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          FilledButton(
                              onPressed: () => Navigator.pop(context, true),
                              child: Text(_t('Open result', '打开结果'))),
                          OutlinedButton.icon(
                            onPressed: () async {
                              await MozeFollowUpReminderStore.shared
                                  .ensureLoaded();
                              if (!context.mounted) return;
                              final bot = '${run['botId'] ?? ''}';
                              final thr = '${run['threadId'] ?? ''}';
                              final runId = '${run['id'] ?? run['runId'] ?? ''}';
                              await showModalBottomSheet<MozeFollowUpReminder>(
                                context: context,
                                isScrollControlled: true,
                                showDragHandle: true,
                                builder: (_) => MozeSetReminderSheet(
                                  store: MozeFollowUpReminderStore.shared,
                                  workspace: widget.workspace.scope,
                                  deviceId: widget.workspace.computerId ?? 'local',
                                  targetKind: MozeReminderTargetKind.routineRun,
                                  source: MozeSourceRef(
                                    workspace: widget.workspace.scope,
                                    deviceId: widget.workspace.computerId ?? 'local',
                                    botId: bot.isEmpty ? null : bot,
                                    threadId: thr.isEmpty ? null : thr,
                                    runId: runId.isEmpty ? null : runId,
                                    displayTitle: entry.title,
                                  ),
                                  defaultTitle: entry.title,
                                ),
                              );
                            },
                            icon: const Icon(Icons.alarm_add_outlined, size: 18),
                            label: Text(_t('Remind me', '稍后提醒')),
                          ),
                        ],
                      )),
              ],
            ]));
      },
    );
    if (question == true &&
        mounted &&
        await widget.workspace.verify() &&
        mounted) {
      Navigator.pop(context, run);
    }
  }

  String _status(MozeRunEntry e) => e.next
      ? _t('Next', '即将运行')
      : switch (e.row['status']) {
          'done' ||
          'completed' ||
          'success' ||
          'succeeded' =>
            _t('Completed', '已完成'),
          'running' => _t('Running', '运行中'),
          'failed' || 'error' => _t('Failed', '失败'),
          'cancelled' || 'canceled' => _t('Cancelled', '已取消'),
          'waiting' => _t('Waiting', '等待中'),
          'missed' => _t('Missed', '已错过'),
          'queued' => _t('Queued', '排队中'),
          _ => '${e.row['status'] ?? '—'}',
        };

  Widget _dayView() {
    final day = _entries.where((e) => DateUtils.isSameDay(e.date, _selected));
    return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(MaterialLocalizations.of(context).formatFullDate(_selected),
              style: MozeStyle.title(context)),
          const SizedBox(height: 8),
          if (_loading)
            const LinearProgressIndicator()
          else if (widget.workspace.isLocal &&
              _next != null &&
              _entries.any((e) => !e.next))
            Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                    onPressed: _load,
                    child: Text(_unavailable
                        ? _t('Retry usage', '重试获取用量')
                        : _t('Load more usage', '加载更多用量')))),
          if (day.isEmpty)
            Text(_t('No runs in the current schedule.', '当前日程中没有该日记录。'),
                style: MozeStyle.metadata(context)),
          for (final e in day) ...[
            if (e != day.first) MozeStyle.divider(context),
            ListTile(
                contentPadding: EdgeInsets.zero,
                title:
                    Text(e.title, maxLines: 2, overflow: TextOverflow.ellipsis),
                subtitle:
                    Text('${_clock501(context, e.date)}  ·  ${_status(e)}',
                        style: MozeStyle.time(context).copyWith(
                            color: switch (e.row['status']) {
                          'failed' ||
                          'error' =>
                            Theme.of(context).colorScheme.error,
                          'running' => Theme.of(context).colorScheme.primary,
                          _ => null,
                        })),
                trailing: AppIcon(Icons.chevron_right,
                    size: MozeStyle.iconSize,
                    color: Theme.of(context).colorScheme.onSurfaceVariant),
                onTap: () => _details(e)),
          ],
          const SizedBox(height: 12),
          MozeReminderListSection(
            store: MozeFollowUpReminderStore.shared,
            includeFuture: true,
            onOpenReminder: (rem) {
              MozeFollowUpReminderStore.shared.markArrived(rem.reminderId);
              if (!mounted) return;
              Navigator.pop(context, {
                'botId': rem.source.botId ?? '',
                'threadId': rem.source.threadId ?? '',
                'runId': rem.source.runId ?? '',
                'messageId': rem.source.messageId ?? '',
                'reminderId': rem.reminderId,
              });
            },
          ),
        ]);
  }

  @override
  Widget build(BuildContext context) {
    final narrow = !usesMozeDesktop(MediaQuery.sizeOf(context).width) ||
        MediaQuery.textScalerOf(context).scale(14) > 18;
    return Scaffold(
      appBar: settingsPageBar(context,
          title: _t('Run calendar', '运行日历'),
          leading: const BackButton(),
          actions: [
            IconButton(
                tooltip: _t('Today', '今天'),
                icon: const AppIcon(Icons.today_outlined),
                onPressed: () => setState(
                    () => _selected = DateUtils.dateOnly(DateTime.now())))
          ]),
      body: SafeArea(
        child: _expired || !widget.workspace.isCurrent
            ? Center(
                child: Text(_t('Workspace changed. Reopen the calendar.',
                    '工作区已变化，请重新打开日历。')))
            : Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 1000),
                  child: ListView(
                      padding: MediaQuery.sizeOf(context).width < 340
                          ? const EdgeInsets.fromLTRB(6, 8, 6, 24)
                          : const EdgeInsets.fromLTRB(
                              MozeStyle.gutter, 8, MozeStyle.gutter, 24),
                      children: [
                        if (narrow) ...[
                          _monthView(context),
                          const SizedBox(height: 20),
                          Padding(
                              padding: EdgeInsets.symmetric(
                                  horizontal:
                                      MediaQuery.sizeOf(context).width < 340
                                          ? 10
                                          : 0),
                              child: _dayView()),
                        ] else
                          Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                SizedBox(
                                    width: 390, child: _monthView(context)),
                                const SizedBox(width: 32),
                                Expanded(child: _dayView()),
                              ]),
                      ]),
                )),
      ),
    );
  }
}

/// No empty percentage or artificial minimum for a zero token count.
/// The precise, accessible values appear in the two corresponding rows.
class MozeRunTokenBar extends StatelessWidget {
  const MozeRunTokenBar({required this.input, required this.output, super.key})
      : assert(input >= 0 && output >= 0);
  final int input, output;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final total = input + output;
    return ExcludeSemantics(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: LinearProgressIndicator(
          key: const ValueKey('run-token-ratio'),
          minHeight: 6,
          borderRadius: const BorderRadius.all(Radius.circular(3)),
          value: total == 0 ? 0 : input / total,
          color: colors.primary,
          backgroundColor:
              total == 0 ? colors.surfaceContainerHigh : colors.tertiary,
        ),
      ),
    );
  }
}
