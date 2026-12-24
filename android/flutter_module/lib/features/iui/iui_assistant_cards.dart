import 'dart:async';
import 'dart:math' as math;

import 'package:fl_clash/ui/color.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../app_icon.dart';
import '../../core/moze_bridge.dart';
import 'iui_choice.dart';
import '../../moze_selectable_text.dart';
import '../../widgets/chat_markdown.dart';
import 'iui_spec.dart';
import 'iui_study_card.dart';
import 'iui_tokens.dart';

typedef IuiMarkdownBuilder = Widget Function(String data);

class IuiAssistantCardView extends StatefulWidget {
  const IuiAssistantCardView({
    required this.kind,
    required this.root,
    required this.previewOnly,
    required this.pairedPhone,
    required this.onPrompt,
    required this.markdownBuilder,
    this.stateValues = const {},
    this.onStateChanged,
    super.key,
  });

  final String kind;
  final Map<String, Object?> root;
  final bool previewOnly;
  final bool pairedPhone;
  final ValueChanged<String> onPrompt;
  final IuiMarkdownBuilder markdownBuilder;
  final Map<String, Object?> stateValues;
  final void Function(String key, Object? value)? onStateChanged;

  @override
  State<IuiAssistantCardView> createState() => _IuiAssistantCardViewState();
}

class _IuiAssistantCardViewState extends State<IuiAssistantCardView> {
  String _filter = 'all';
  bool _showAll = false;
  bool _diffOnly = false;
  bool _transfersOnly = false;
  bool _sideBySideDiff = false;
  int _selectedFileIndex = 0;
  int _agendaShiftMinutes = 0;
  final Set<int> _expandedIndices = <int>{};

  static final _hhmmPattern = RegExp(r'\b([01]?\d|2[0-3]):([0-5]\d)\b');

  static String _shiftTimeText(String raw, int shiftMin) {
    if (shiftMin == 0 || raw.isEmpty) return raw;
    return raw.replaceAllMapped(_hhmmPattern, (m) {
      final hh = int.parse(m[1]!);
      final mm = int.parse(m[2]!);
      final total = hh * 60 + mm + shiftMin;
      final norm = ((total % 1440) + 1440) % 1440;
      final day = (total - norm) ~/ 1440;
      final h = (norm ~/ 60).toString().padLeft(2, '0');
      final min = (norm % 60).toString().padLeft(2, '0');
      return day == 0 ? '$h:$min' : '$h:$min(${day > 0 ? '+' : ''}${day}d)';
    });
  }

  @override
  void didUpdateWidget(IuiAssistantCardView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.kind != widget.kind) {
      _filter = 'all';
      _showAll = false;
      _diffOnly = false;
      _transfersOnly = false;
      _sideBySideDiff = false;
      _selectedFileIndex = 0;
      _agendaShiftMinutes = 0;
      _expandedIndices.clear();
    }
  }

  @override
  Widget build(BuildContext context) {
    return switch (widget.kind) {
      'agenda' => _buildAgenda(context),
      'itinerary' => _buildItinerary(context),
      'decision' => _buildDecision(context),
      'budget' => _buildBudget(context),
      'study-steps' => IuiStudyStepsView(
          root: widget.root,
          previewOnly: widget.previewOnly,
          pairedPhone: widget.pairedPhone,
          markdownBuilder: widget.markdownBuilder,
          stateValues: widget.stateValues,
          onStateChanged: widget.onStateChanged,
        ),
      'file-diff' => _buildFileDiff(context),
      'follow-up' => _buildFollowUp(context),
      'sources' => _buildSources(context),
      _ => _weakFallback(context),
    };
  }

  Widget _weakFallback(BuildContext context) {
    final captionShown = iuiString(widget.root['caption']);
    final text = _firstNonEmpty([
      widget.root['fallback_text'],
      widget.root['note'],
      widget.root['text'],
      widget.root['summary'],
    ]);
    if (text.isNotEmpty && text != captionShown) {
      return widget.markdownBuilder(text);
    }
    if (captionShown.isNotEmpty) return const SizedBox.shrink();
    return Text(
      mozeT(context, 'No structured details available.', '暂无可展示的结构化详情。'),
      style: Theme.of(context)
          .textTheme
          .bodySmall
          ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
    );
  }

  Widget _noticeBanner(BuildContext context, String text, {Color? tone}) {
    final scheme = Theme.of(context).colorScheme;
    final color = tone ?? scheme.onSurfaceVariant;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text(
        text,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(color: color),
      ),
    );
  }

  Widget _pill(BuildContext context, String label,
      {Color? fg, Color? bg}) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: bg ?? scheme.surfaceContainerHighest.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: fg ?? scheme.onSurfaceVariant,
              fontWeight: FontWeight.w600,
            ),
      ),
    );
  }

  // ------------------------------------------------------------------ Agenda
  Widget _buildAgenda(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final r = widget.root;
    final items = iuiMapList(r['items'], stringKey: 'title');
    if (items.isEmpty) return _weakFallback(context);

    final date = iuiString(r['date']).isNotEmpty
        ? iuiString(r['date'])
        : iuiString(r['day']);
    final mode = iuiString(r['mode']).isNotEmpty
        ? iuiString(r['mode']).toLowerCase()
        : iuiString(r['status']).toLowerCase();
    final isConfirmed = mode == 'confirmed' || mode == 'real';
    final hasLeave = items.any((e) =>
        iuiString(e['leaveAt']).isNotEmpty ||
        iuiString(e['departAt']).isNotEmpty);
    final hasConflicts = items.any((e) {
      final st = iuiString(e['status']).toLowerCase();
      return st == 'conflict' || st == 'tentative' || st == 'warn';
    });

    final filtered = <({int index, Map<String, Object?> item})>[];
    for (var i = 0; i < items.length; i++) {
      final item = items[i];
      final st = iuiString(item['status']).toLowerCase();
      final leave =
          iuiString(item['leaveAt']).isNotEmpty ||
          iuiString(item['departAt']).isNotEmpty;
      if (_filter == 'leave' && !leave) continue;
      if (_filter == 'attention' &&
          st != 'conflict' &&
          st != 'tentative' &&
          st != 'warn' &&
          st != 'unknown') {
        continue;
      }
      filtered.add((index: i, item: item));
    }
    final visible = _showAll || filtered.length <= 5
        ? filtered
        : filtered.take(5).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _noticeBanner(
          context,
          [
            if (date.isNotEmpty) date,
            isConfirmed
                ? mozeT(context, 'Confirmed schedule', '已确认日程')
                : mozeT(context, 'Suggested plan · does not edit your calendar',
                    '日程建议预览 · 不会自动写入日历'),
          ].join(' · '),
        ),
        if (hasLeave || hasConflicts) ...[
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              _filterChip(context, 'all', mozeT(context, 'All', '全部')),
              if (hasLeave)
                _filterChip(
                    context, 'leave', mozeT(context, 'With leave-by', '需按时出发')),
              if (hasConflicts)
                _filterChip(context, 'attention',
                    mozeT(context, 'Tentative / conflict', '待定与冲突')),
            ],
          ),
          const SizedBox(height: 8),
        ],
        if (!widget.previewOnly &&
            items.any((e) => _hhmmPattern.hasMatch(iuiString(e['time'])))) ...[
          Wrap(
            spacing: 6,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              IuiQuietChip(
                dense: true,
                label: '−15m',
                selected: false,
                onTap: _agendaShiftMinutes <= -180
                    ? null
                    : () => setState(() => _agendaShiftMinutes -= 15),
              ),
              IuiQuietChip(
                dense: true,
                label: '+15m',
                selected: false,
                onTap: _agendaShiftMinutes >= 180
                    ? null
                    : () => setState(() => _agendaShiftMinutes += 15),
              ),
              if (_agendaShiftMinutes != 0)
                IuiQuietChip(
                  dense: true,
                  label: mozeT(
                    context,
                    'Reset (${_agendaShiftMinutes > 0 ? '+' : ''}${_agendaShiftMinutes}m)',
                    '复位（${_agendaShiftMinutes > 0 ? '+' : ''}$_agendaShiftMinutes 分钟）',
                  ),
                  selected: true,
                  onTap: () => setState(() => _agendaShiftMinutes = 0),
                ),
            ],
          ),
          const SizedBox(height: 6),
        ],
        if (visible.isEmpty)
          Text(
            mozeT(context, 'No matching agenda items.', '当前筛选下没有日程项。'),
            style: Theme.of(context)
                .textTheme
                .bodySmall
                ?.copyWith(color: scheme.onSurfaceVariant),
          ),
        for (var i = 0; i < visible.length; i++) ...[
          if (i > 0)
            Divider(
                height: 12,
                color: scheme.outlineVariant.withValues(alpha: 0.28)),
          _agendaRow(context, visible[i].item, visible[i].index),
        ],
        if (filtered.length > 5)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: () => setState(() => _showAll = !_showAll),
              child: Text(_showAll
                  ? mozeT(context, 'Show fewer', '收起')
                  : mozeT(context, 'Show all ${filtered.length} items',
                      '展开全部 ${filtered.length} 项')),
            ),
          ),
      ],
    );
  }

  Widget _agendaRow(
      BuildContext context, Map<String, Object?> item, int index) {
    final scheme = Theme.of(context).colorScheme;
    final rawTime = iuiString(item['time']).isNotEmpty
        ? iuiString(item['time'])
        : mozeT(context, 'Time TBD', '时间待定');
    final time = _shiftTimeText(rawTime, _agendaShiftMinutes);
    final leave = _shiftTimeText(
        _firstNonEmpty([item['leaveAt'], item['departAt']]),
        _agendaShiftMinutes);
    final title = iuiString(item['title']).isNotEmpty
        ? iuiString(item['title'])
        : iuiString(item['label']);
    final location =
        _firstNonEmpty([item['location'], item['place']]);
    final travel = _firstNonEmpty([item['travel'], item['commute']]);
    final status = iuiString(item['status']).toLowerCase();
    final note = _firstNonEmpty([item['note'], item['detail'], item['prep']]);
    final prompt = iuiString(item['actionPrompt']);
    final isExpanded = _expandedIndices.contains(index);
    final hasDetails =
        note.isNotEmpty || travel.isNotEmpty || (!widget.previewOnly && prompt.isNotEmpty);

    Color statusColor = scheme.onSurfaceVariant;
    String? statusLabel;
    if (status == 'conflict' || status == 'warn') {
      statusColor = IuiTokens.semanticInk(context, 'error');
      statusLabel = mozeT(context, 'Conflict', '冲突');
    } else if (status == 'tentative' || status == 'suggested') {
      statusColor = IuiTokens.semanticInk(context, 'warn');
      statusLabel = mozeT(context, 'Suggested', '建议');
    } else if (status == 'confirmed') {
      statusColor = IuiTokens.semanticInk(context, 'ok');
      statusLabel = mozeT(context, 'Confirmed', '已定');
    } else if (status == 'unknown') {
      statusLabel = mozeT(context, 'Unknown', '未知');
    }

    final isConflict = status == 'conflict' || status == 'warn';
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: hasDetails
          ? () => setState(() {
                if (!_expandedIndices.remove(index)) _expandedIndices.add(index);
              })
          : null,
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
        decoration: BoxDecoration(
          border: Border(
            left: BorderSide(
              color: isConflict
                  ? statusColor.withValues(alpha: 0.78)
                  : IuiTokens.hairline(scheme),
              width: isConflict ? 2.5 : 1.5,
            ),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 10,
              runSpacing: 2,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  time,
                  style: IuiTokens.metaStyle(
                    context,
                    color: isConflict ? statusColor : scheme.onSurfaceVariant,
                  ).copyWith(fontWeight: FontWeight.w600),
                ),
                if (leave.isNotEmpty)
                  Text(
                    '${mozeT(context, 'Leave', '出发')} $leave',
                    style: IuiTokens.metaStyle(context),
                  ),
                if (statusLabel != null && status != 'confirmed')
                  IuiMetaTag(statusLabel, tone: isConflict ? 'error' : 'warn'),
              ],
            ),
            const SizedBox(height: 4),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Text(
                    title.isEmpty ? '—' : title,
                    style: Theme.of(context)
                        .textTheme
                        .titleSmall
                        ?.copyWith(fontWeight: FontWeight.w600),
                  ),
                ),
                if (hasDetails)
                  AppIcon(
                    isExpanded ? Icons.expand_less : Icons.expand_more,
                    size: 18,
                    color: scheme.onSurfaceVariant,
                  ),
              ],
            ),
            if (location.isNotEmpty || travel.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  [location, travel].where((s) => s.isNotEmpty).join(' · '),
                  style: Theme.of(context)
                      .textTheme
                      .bodySmall
                      ?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ),
            if (isExpanded && hasDetails) ...[
              if (note.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    note,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
              if (!widget.previewOnly && prompt.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: FilledButton.tonal(
                    onPressed: () => widget.onPrompt(prompt),
                    child: Text(mozeT(context, 'Draft reminder', '填入提醒草稿')),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }

  // --------------------------------------------------------------- Itinerary
  Widget _buildItinerary(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final r = widget.root;
    final legs = iuiMapList(r['legs'], stringKey: 'title');
    if (legs.isEmpty) return _weakFallback(context);

    final origin = iuiString(r['origin']);
    final destination = iuiString(r['destination']);
    final totalDuration = iuiString(r['totalDuration']);
    final status = iuiString(r['status']).toLowerCase();
    final source = iuiString(r['source']);
    final updatedAt = _firstNonEmpty([r['updatedAt'], r['asOf']]);

    final displayed = <({int index, Map<String, Object?> leg})>[];
    for (var i = 0; i < legs.length; i++) {
      final leg = legs[i];
      final mode = iuiString(leg['mode']).toLowerCase();
      final hasTransfer = iuiString(leg['transferNote']).isNotEmpty ||
          iuiString(leg['buffer']).isNotEmpty ||
          mode == 'transfer' ||
          i == 0 ||
          i == legs.length - 1;
      if (_transfersOnly && !hasTransfer) continue;
      displayed.add((index: i, leg: leg));
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (origin.isNotEmpty || destination.isNotEmpty || totalDuration.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Wrap(
              spacing: 8,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (origin.isNotEmpty || destination.isNotEmpty)
                  Text(
                    '${origin.isEmpty ? '?' : origin} → ${destination.isEmpty ? '?' : destination}',
                    style: Theme.of(context)
                        .textTheme
                        .titleSmall
                        ?.copyWith(fontWeight: FontWeight.w700),
                  ),
                if (totalDuration.isNotEmpty)
                  _pill(context, totalDuration,
                      fg: scheme.primary,
                      bg: scheme.primaryContainer.withValues(alpha: 0.45)),
                _pill(
                  context,
                  status == 'booked' || status == 'confirmed'
                      ? mozeT(context, 'Booked', '已出票')
                      : status == 'real'
                          ? mozeT(context, 'Reported', '给定行程')
                          : mozeT(context, 'Suggested route', '建议路线'),
                ),
              ],
            ),
          ),
        if (source.isNotEmpty || updatedAt.isNotEmpty)
          _noticeBanner(
            context,
            [
              if (source.isNotEmpty) '${mozeT(context, 'Source', '来源')}: $source',
              if (updatedAt.isNotEmpty) updatedAt,
            ].join(' · '),
          ),
        if (legs.length >= 3) ...[
          Align(
            alignment: Alignment.centerLeft,
            child: IuiChoice(toggle: true,
              label: Text(mozeT(context, 'Transfers & endpoints only', '仅看换乘与起止')),
              selected: _transfersOnly,
              onSelected: (v) => setState(() => _transfersOnly = v),
            ),
          ),
          const SizedBox(height: 6),
        ],
        for (var i = 0; i < displayed.length; i++) ...[
          _itineraryLegRow(context, displayed[i].leg, displayed[i].index,
              isLast: i == displayed.length - 1),
          if (i < displayed.length - 1 &&
              iuiString(displayed[i].leg['buffer']).isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(left: 28, top: 2, bottom: 4),
              child: Text(
                '${mozeT(context, 'Transfer buffer', '换乘预留')}: ${iuiString(displayed[i].leg['buffer'])}',
                style: Theme.of(context)
                    .textTheme
                    .labelSmall
                    ?.copyWith(color: scheme.warning, fontWeight: FontWeight.w600),
              ),
            ),
        ],
      ],
    );
  }

  Widget _itineraryLegRow(
    BuildContext context,
    Map<String, Object?> leg,
    int index, {
    required bool isLast,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final mode = iuiString(leg['mode']).toLowerCase();
    final title = _firstNonEmpty([leg['title'], leg['line'], leg['carrier']]);
    final departTime = iuiString(leg['departTime']);
    final arriveTime = iuiString(leg['arriveTime']);
    final from = iuiString(leg['from']);
    final to = iuiString(leg['to']);
    final duration = iuiString(leg['duration']);
    final detailParts = [
      if (iuiString(leg['platform']).isNotEmpty)
        '${mozeT(context, 'Platform/Gate', '站台/登机口')}: ${iuiString(leg['platform'])}',
      if (iuiString(leg['seat']).isNotEmpty)
        '${mozeT(context, 'Seat', '座位')}: ${iuiString(leg['seat'])}',
      if (iuiString(leg['cost']).isNotEmpty)
        '${mozeT(context, 'Fare', '费用')}: ${iuiString(leg['cost'])}',
      if (iuiString(leg['transferNote']).isNotEmpty)
        iuiString(leg['transferNote']),
      if (iuiString(leg['detail']).isNotEmpty) iuiString(leg['detail']),
    ];
    final isExpanded = _expandedIndices.contains(index);

    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: detailParts.isEmpty
          ? null
          : () => setState(() {
                if (!_expandedIndices.remove(index)) _expandedIndices.add(index);
              }),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                width: 24,
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: AppIcon(_legIcon(mode), size: 18, color: scheme.primary),
                    ),
                    if (!isLast)
                      Expanded(
                        child: Container(
                          width: 1.5,
                          margin: const EdgeInsets.symmetric(vertical: 3),
                          color: scheme.outlineVariant.withValues(alpha: 0.5),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 8,
                        runSpacing: 2,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            title.isEmpty ? mode : title,
                            style: Theme.of(context)
                                .textTheme
                                .titleSmall
                                ?.copyWith(fontWeight: FontWeight.w600),
                          ),
                          if (duration.isNotEmpty)
                            _pill(context, duration),
                          if (detailParts.isNotEmpty)
                            AppIcon(
                              isExpanded ? Icons.expand_less : Icons.expand_more,
                              size: 16,
                              color: scheme.onSurfaceVariant,
                            ),
                        ],
                      ),
                      if (from.isNotEmpty ||
                          to.isNotEmpty ||
                          departTime.isNotEmpty ||
                          arriveTime.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(
                            [
                              if (departTime.isNotEmpty || arriveTime.isNotEmpty)
                                '${departTime.isEmpty ? '?' : departTime}–${arriveTime.isEmpty ? '?' : arriveTime}',
                              if (from.isNotEmpty || to.isNotEmpty)
                                '${from.isEmpty ? '?' : from} → ${to.isEmpty ? '?' : to}',
                            ].join(' · '),
                            style: Theme.of(context)
                                .textTheme
                                .bodySmall
                                ?.copyWith(color: scheme.onSurfaceVariant),
                          ),
                        ),
                      if (isExpanded && detailParts.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              for (final line in detailParts)
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 2),
                                  child: Text(
                                    line,
                                    style: Theme.of(context).textTheme.bodySmall,
                                  ),
                                ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  IconData _legIcon(String mode) {
    if (mode.contains('walk') || mode.contains('步')) {
      return Icons.directions_walk;
    }
    if (mode.contains('flight') || mode.contains('air') || mode.contains('飞')) {
      return Icons.flight;
    }
    if (mode.contains('metro') || mode.contains('subway') || mode.contains('地铁')) {
      return Icons.subway_outlined;
    }
    if (mode.contains('rail') || mode.contains('train') || mode.contains('高') || mode.contains('火车')) {
      return Icons.train_outlined;
    }
    if (mode.contains('bus') || mode.contains('公交')) {
      return Icons.directions_bus_outlined;
    }
    if (mode.contains('car') || mode.contains('taxi') || mode.contains('车')) {
      return Icons.directions_car_outlined;
    }
    return Icons.swap_horiz;
  }

  // ---------------------------------------------------------------- Decision
  Widget _buildDecision(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final r = widget.root;
    final options = iuiMapList(r['options'], stringKey: 'title');
    if (options.isEmpty) return _weakFallback(context);

    final conclusion =
        _firstNonEmpty([r['recommendation'], r['conclusion']]);
    final criteriaLabels = <String>[];
    if (r['criteria'] is List) {
      for (final c in r['criteria'] as List) {
        final s = '$c'.trim();
        if (s.isNotEmpty && !criteriaLabels.contains(s)) criteriaLabels.add(s);
      }
    }
    for (final opt in options) {
      for (final f in iuiMapList(opt['fields'], stringKey: 'label')) {
        final lbl = iuiString(f['label']);
        if (lbl.isNotEmpty && !criteriaLabels.contains(lbl)) {
          criteriaLabels.add(lbl);
        }
      }
    }

    String valueFor(Map<String, Object?> opt, String criterion) {
      for (final f in iuiMapList(opt['fields'], stringKey: 'label')) {
        if (iuiString(f['label']) == criterion) {
          return iuiDisplayValue(f['value'], emptyFallback: '未知');
        }
      }
      return '—';
    }

    final diffCriteria = <String>[];
    for (final c in criteriaLabels) {
      final vals = options
          .map((opt) => valueFor(opt, c).trim().toLowerCase())
          .toSet();
      if (!_diffOnly || vals.length > 1) {
        diffCriteria.add(c);
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (conclusion.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              conclusion,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurface,
                    fontWeight: FontWeight.w600,
                  ),
            ),
          ),
        if (criteriaLabels.isNotEmpty && options.length >= 2) ...[
          Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              IuiChoice(toggle: true,
                key: const ValueKey('iui-decision-diff-only'),
                label: Text(mozeT(context, 'Differences only', '只看差异')),
                selected: _diffOnly,
                onSelected: (v) => setState(() => _diffOnly = v),
              ),
              if (_diffOnly)
                Text(
                  '${diffCriteria.length}/${criteriaLabels.length}',
                  style: Theme.of(context)
                      .textTheme
                      .labelSmall
                      ?.copyWith(color: scheme.onSurfaceVariant),
                ),
            ],
          ),
          const SizedBox(height: 8),
        ],
        if (_diffOnly && diffCriteria.isEmpty && criteriaLabels.isNotEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Text(
              mozeT(context, 'All compared dimensions have identical values.',
                  '所有对比维度的数值完全一致，暂无差异项。'),
              style: Theme.of(context)
                  .textTheme
                  .bodySmall
                  ?.copyWith(color: scheme.onSurfaceVariant),
            ),
          )
        else
          LayoutBuilder(builder: (context, c) {
            final useColumns = c.maxWidth >= 600 && options.length <= 3;
            if (useColumns) {
              return IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var i = 0; i < options.length; i++) ...[
                      if (i > 0)
                        Container(
                          width: 1,
                          margin: const EdgeInsets.symmetric(horizontal: 14),
                          color: IuiTokens.hairline(scheme),
                        ),
                      Expanded(
                        child: _decisionOptionBlock(
                          context,
                          options[i],
                          i,
                          diffCriteria,
                          valueFor,
                        ),
                      ),
                    ],
                  ],
                ),
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < options.length; i++) ...[
                  if (i > 0) const IuiDivider(height: 16),
                  _decisionOptionBlock(
                    context,
                    options[i],
                    i,
                    diffCriteria,
                    valueFor,
                  ),
                ],
              ],
            );
          }),
      ],
    );
  }

  Widget _decisionOptionBlock(
    BuildContext context,
    Map<String, Object?> opt,
    int index,
    List<String> visibleCriteria,
    String Function(Map<String, Object?>, String) valueFor,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final title = iuiString(opt['title']).ifEmpty(() => 'Option ${index + 1}');
    final badge = iuiString(opt['badge']);
    final recommended = opt['recommended'] == true;
    final summary = iuiString(opt['summary']);
    final pros = _stringList(opt['pros']);
    final cons = _stringList(opt['cons']);
    final prompt = iuiString(opt['actionPrompt']);
    final hasExtra = pros.isNotEmpty || cons.isNotEmpty;
    final isExpanded = _expandedIndices.contains(index);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              title,
              style: Theme.of(context)
                  .textTheme
                  .titleSmall
                  ?.copyWith(fontWeight: FontWeight.w700),
            ),
            if (recommended || badge.isNotEmpty)
              _pill(
                context,
                badge.isNotEmpty
                    ? badge
                    : mozeT(context, 'Suggested', '建议'),
                fg: recommended ? scheme.primary : scheme.onSurfaceVariant,
                bg: recommended
                    ? scheme.primaryContainer.withValues(alpha: 0.55)
                    : null,
              ),
          ],
        ),
        if (summary.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 3),
            child: Text(
              summary,
              style: Theme.of(context)
                  .textTheme
                  .bodySmall
                  ?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ),
        if (visibleCriteria.isNotEmpty) ...[
          const SizedBox(height: 6),
          for (final c in visibleCriteria)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2.5),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    flex: 4,
                    child: Text(
                      c,
                      style: Theme.of(context)
                          .textTheme
                          .bodySmall
                          ?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    flex: 6,
                    child: Text(
                      valueFor(opt, c),
                      textAlign: TextAlign.end,
                      style: Theme.of(context)
                          .textTheme
                          .bodySmall
                          ?.copyWith(fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              ),
            ),
        ],
        if (hasExtra)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                visualDensity: VisualDensity.compact,
              ),
              onPressed: () => setState(() {
                if (!_expandedIndices.remove(index)) _expandedIndices.add(index);
              }),
              child: Text(isExpanded
                  ? mozeT(context, 'Hide pros & cons', '收起优缺点')
                  : mozeT(context, 'Pros & cons', '展开优缺点')),
            ),
          ),
        if (isExpanded && hasExtra)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final p in pros)
                  Text('+ $p',
                      style: Theme.of(context)
                          .textTheme
                          .bodySmall
                          ?.copyWith(color: scheme.success)),
                for (final c in cons)
                  Text('− $c',
                      style: Theme.of(context)
                          .textTheme
                          .bodySmall
                          ?.copyWith(color: scheme.error)),
              ],
            ),
          ),
        if (!widget.previewOnly && prompt.isNotEmpty)
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton.tonal(
              onPressed: () => widget.onPrompt(prompt),
              child: Text(mozeT(context, 'Choose option', '选择此方案')),
            ),
          ),
      ],
    );
  }

  // ------------------------------------------------------------------ Budget
  Widget _buildBudget(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final r = widget.root;
    final currency = iuiString(r['currency']);
    final period = iuiString(r['period']);
    final mode = iuiString(r['mode']).toLowerCase();
    final totalBudget = iuiAsFiniteDouble(
        r['totalBudget'] ?? r['limit'] ?? r['budget'] ?? r['total']);
    final spentInput =
        iuiAsFiniteDouble(r['spent'] ?? r['used'] ?? r['actual']);
    final categories = iuiMapList(r['categories'], stringKey: 'label');

    final computedSpent = spentInput ??
        (categories.isNotEmpty &&
                categories.any((c) =>
                    iuiAsFiniteDouble(c['spent'] ?? c['used'] ?? c['amount']) !=
                    null)
            ? categories.fold<double>(
                0,
                (sum, c) =>
                    sum +
                    (iuiAsFiniteDouble(
                            c['spent'] ?? c['used'] ?? c['amount']) ??
                        0))
            : null);

    final remaining = iuiAsFiniteDouble(r['remaining']) ??
        (totalBudget != null && computedSpent != null
            ? totalBudget - computedSpent
            : null);

    if (totalBudget == null && computedSpent == null && categories.isEmpty) {
      return _weakFallback(context);
    }

    String fmtMoney(double? v) {
      if (v == null) return mozeT(context, 'Unknown', '未知');
      return IuiFormat.money(v, currency);
    }

    final ratio = (totalBudget != null && totalBudget > 0 && computedSpent != null)
        ? (computedSpent / totalBudget).clamp(0.0, 1.5)
        : null;
    final isOver = remaining != null && remaining < 0;

    final filteredCats = <({int index, Map<String, Object?> cat})>[];
    for (var i = 0; i < categories.length; i++) {
      final c = categories[i];
      final alloc = iuiAsFiniteDouble(c['allocated'] ?? c['budget'] ?? c['limit']);
      final used = iuiAsFiniteDouble(c['spent'] ?? c['used'] ?? c['amount']);
      final overOrNear = alloc != null && alloc > 0 && used != null && used >= alloc * 0.85;
      if (_filter == 'attention' && !overOrNear) continue;
      if (_filter == 'under' && overOrNear) continue;
      filteredCats.add((index: i, cat: c));
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _noticeBanner(
          context,
          [
            if (period.isNotEmpty) period,
            mode == 'actual' || mode == 'real'
                ? mozeT(context, 'Recorded spend', '实际账目统计')
                : mozeT(context, 'Budget estimate', '预算参考估算'),
          ].join(' · '),
        ),
        Wrap(
          spacing: 16,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.end,
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  isOver
                      ? mozeT(context, 'Over budget', '已超出预算')
                      : mozeT(context, 'Remaining', '预算余量'),
                  style: Theme.of(context)
                      .textTheme
                      .labelSmall
                      ?.copyWith(color: scheme.onSurfaceVariant),
                ),
                Text(
                  isOver ? fmtMoney(remaining.abs()) : fmtMoney(remaining),
                  style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                        color: isOver ? scheme.error : scheme.onSurface,
                      ),
                ),
              ],
            ),
            if (computedSpent != null || totalBudget != null)
              Text(
                '${mozeT(context, 'Spent', '已用')} ${fmtMoney(computedSpent)} / ${fmtMoney(totalBudget)}',
                style: Theme.of(context)
                    .textTheme
                    .bodySmall
                    ?.copyWith(color: scheme.onSurfaceVariant),
              ),
          ],
        ),
        if (ratio != null) ...[
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(99),
            child: LinearProgressIndicator(
              value: ratio.clamp(0.0, 1.0),
              minHeight: 5,
              backgroundColor: IuiTokens.softSurface(scheme),
              color: isOver
                  ? IuiTokens.semanticInk(context, 'error')
                  : (ratio >= 0.85
                      ? IuiTokens.semanticInk(context, 'warn')
                      : IuiTokens.dataPalette(scheme).first),
            ),
          ),
        ],
        if (categories.length >= 3) ...[
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              _filterChip(context, 'all', mozeT(context, 'All', '全部')),
              _filterChip(context, 'attention',
                  mozeT(context, 'Near / over', '接近或超支')),
              _filterChip(
                  context, 'under', mozeT(context, 'Has room', '仍有余量')),
            ],
          ),
        ],
        const SizedBox(height: 8),
        for (var i = 0; i < filteredCats.length; i++) ...[
          if (i > 0)
            Divider(
                height: 12,
                color: scheme.outlineVariant.withValues(alpha: 0.28)),
          _budgetCatRow(
              context, filteredCats[i].cat, filteredCats[i].index, fmtMoney),
        ],
      ],
    );
  }

  Widget _budgetCatRow(
    BuildContext context,
    Map<String, Object?> cat,
    int index,
    String Function(double?) fmtMoney,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final label = iuiString(cat['label']).ifEmpty(() => '—');
    final alloc = iuiAsFiniteDouble(cat['allocated'] ?? cat['budget'] ?? cat['limit']);
    final used = iuiAsFiniteDouble(cat['spent'] ?? cat['used'] ?? cat['amount']);
    final rem = (alloc != null && used != null) ? alloc - used : null;
    final note = iuiString(cat['note']);
    final subItems = iuiMapList(cat['items'], stringKey: 'label');
    final isExpanded = _expandedIndices.contains(index);
    final hasDetails = note.isNotEmpty || subItems.isNotEmpty;
    final ratio =
        (alloc != null && alloc > 0 && used != null) ? used / alloc : null;
    final barColor = ratio == null
        ? IuiTokens.dataPalette(scheme).first
        : (ratio > 1.0
            ? IuiTokens.semanticInk(context, 'error')
            : (ratio >= 0.85
                ? IuiTokens.semanticInk(context, 'warn')
                : IuiTokens.dataPalette(scheme).first));

    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: hasDetails
          ? () => setState(() {
                if (!_expandedIndices.remove(index)) _expandedIndices.add(index);
              })
          : null,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    label,
                    style: Theme.of(context)
                        .textTheme
                        .bodyMedium
                        ?.copyWith(fontWeight: FontWeight.w600),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  rem != null
                      ? '${rem < 0 ? mozeT(context, 'Over', '超') : mozeT(context, 'Left', '余')} ${fmtMoney(rem.abs())}'
                      : fmtMoney(used ?? alloc),
                  style: Theme.of(context).textTheme.labelMedium?.copyWith(
                        color: rem != null && rem < 0
                            ? scheme.error
                            : scheme.onSurface,
                        fontWeight: FontWeight.w700,
                      ),
                ),
              ],
            ),
            if (ratio != null) ...[
              const SizedBox(height: 5),
              ClipRRect(
                borderRadius: BorderRadius.circular(99),
                child: LinearProgressIndicator(
                  value: ratio.clamp(0.0, 1.0),
                  minHeight: 4,
                  color: barColor,
                ),
              ),
            ],
            if (alloc != null && used != null)
              Padding(
                padding: const EdgeInsets.only(top: 3),
                child: Text(
                  '${mozeT(context, 'Spent', '已用')} ${fmtMoney(used)} / ${mozeT(context, 'Budget', '预算')} ${fmtMoney(alloc)}',
                  style: Theme.of(context)
                      .textTheme
                      .labelSmall
                      ?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ),
            if (isExpanded && hasDetails) ...[
              if (note.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 5),
                  child: Text(note, style: Theme.of(context).textTheme.bodySmall),
                ),
              for (final sub in subItems)
                Padding(
                  padding: const EdgeInsets.only(top: 3, left: 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(iuiString(sub['label']),
                            style: Theme.of(context).textTheme.bodySmall),
                      ),
                      Text(
                        fmtMoney(iuiAsFiniteDouble(sub['value'] ?? sub['amount'])),
                        style: Theme.of(context).textTheme.labelSmall,
                      ),
                    ],
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }

  // --------------------------------------------------------------- File Diff
  Widget _buildFileDiff(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final r = widget.root;
    final files = iuiMapList(r['files'], stringKey: 'path');
    final activeFile = files.isNotEmpty
        ? files[_selectedFileIndex.clamp(0, files.length - 1)]
        : r;

    final filePath =
        _firstNonEmpty([activeFile['path'], activeFile['file'], r['path']]);
    final status = _firstNonEmpty([activeFile['status'], r['status']]).toLowerCase();
    final lines = _extractDiffLines(activeFile);
    if (lines.isEmpty) return _weakFallback(context);

    final addedCount = lines.where((l) => l.kind == 'add').length;
    final removedCount = lines.where((l) => l.kind == 'remove').length;

    final filtered = [
      for (final l in lines)
        if (_filter == 'all' ||
            (_filter == 'changes' && l.kind != 'context') ||
            (_filter == 'add' && l.kind == 'add') ||
            (_filter == 'remove' && l.kind == 'remove'))
          l,
    ];

    final visibleLines =
        _showAll || filtered.length <= 24 ? filtered : filtered.take(24).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _noticeBanner(
          context,
          [
            status == 'applied' || status == 'real'
                ? mozeT(context, 'Applied file changes', '已应用的文件变更')
                : mozeT(context, 'Diff preview · does not modify files',
                    '变更对比预览 · 不会自动改动文件'),
            '+$addedCount',
            '-$removedCount',
          ].join(' · '),
        ),
        if (files.length > 1) ...[
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (var i = 0; i < files.length; i++)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: IuiChoice(
                      label: Text(_shortFileName(
                          iuiString(files[i]['path']).ifEmpty(() => 'File ${i + 1}'))),
                      selected: _selectedFileIndex == i,
                      onSelected: (_) => setState(() {
                        _selectedFileIndex = i;
                        _showAll = false;
                      }),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 6),
        ],
        if (filePath.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: MozeSelectableText(
              filePath,
              style: Theme.of(context)
                  .textTheme
                  .labelMedium
                  ?.copyWith(
                    fontFamily: 'monospace',
                    fontFamilyFallback: const [
                      'Roboto Mono',
                      'Menlo',
                      'GoogleSans',
                      'NotoSansSC',
                      'sans-serif'
                    ],
                  ),
            ),
          ),
        Wrap(
          spacing: 6,
          runSpacing: 4,
          children: [
            _filterChip(context, 'all', mozeT(context, 'All', '全部')),
            _filterChip(context, 'changes', mozeT(context, 'Changes', '仅变更')),
            _filterChip(context, 'add', '+$addedCount'),
            _filterChip(context, 'remove', '-$removedCount'),
            if (addedCount > 0 && removedCount > 0)
              IuiChoice(toggle: true,
                label: Text(_sideBySideDiff
                    ? mozeT(context, 'Unified', '统一视图')
                    : mozeT(context, 'Before / After', '前后对照')),
                selected: _sideBySideDiff,
                onSelected: (v) => setState(() => _sideBySideDiff = v),
              ),
          ],
        ),
        const SizedBox(height: 8),
        if (_sideBySideDiff)
          _buildBeforeAfterDiff(context, visibleLines)
        else
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHighest.withValues(alpha: 0.45),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final line in visibleLines)
                  _diffLineWidget(context, line),
              ],
            ),
          ),
        Row(
          children: [
            if (filtered.length > 24)
              TextButton(
                onPressed: () => setState(() => _showAll = !_showAll),
                child: Text(_showAll
                    ? mozeT(context, 'Show fewer lines', '收起更多行')
                    : mozeT(context, 'Show all ${filtered.length} lines',
                        '展开全部 ${filtered.length} 行')),
              ),
            const Spacer(),
            TextButton.icon(
              onPressed: () {
                final text = lines.map((l) => '${l.prefix}${l.text}').join('\n');
                unawaited(Clipboard.setData(ClipboardData(text: text)));
                ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
                  content: Text(mozeT(context, 'Copied diff', '已复制差异')),
                  duration: const Duration(seconds: 2),
                ));
              },
              icon: const AppIcon(Icons.copy, size: 15),
              label: Text(mozeT(context, 'Copy diff', '复制差异')),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildBeforeAfterDiff(
      BuildContext context, List<({String kind, String prefix, String text})> lines) {
    final scheme = Theme.of(context).colorScheme;
    final before = [
      for (final l in lines)
        if (l.kind == 'remove' || l.kind == 'context') l,
    ];
    final after = [
      for (final l in lines)
        if (l.kind == 'add' || l.kind == 'context') l,
    ];

    Widget pane(String header,
        List<({String kind, String prefix, String text})> items) {
      return Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHighest.withValues(alpha: 0.45),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              header,
              style: Theme.of(context)
                  .textTheme
                  .labelSmall
                  ?.copyWith(color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 4),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final l in items) _diffLineWidget(context, l),
                ],
              ),
            ),
          ],
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        pane(mozeT(context, 'Before', '修改前'), before),
        const SizedBox(height: 8),
        pane(mozeT(context, 'After', '修改后'), after),
      ],
    );
  }

  Widget _diffLineWidget(
      BuildContext context, ({String kind, String prefix, String text}) line) {
    final scheme = Theme.of(context).colorScheme;
    final Color? bg = switch (line.kind) {
      'add' => scheme.success.withValues(alpha: 0.14),
      'remove' => scheme.error.withValues(alpha: 0.14),
      'hunk' => scheme.primary.withValues(alpha: 0.10),
      _ => null,
    };
    final Color fg = switch (line.kind) {
      'add' => scheme.success,
      'remove' => scheme.error,
      'hunk' => scheme.primary,
      _ => scheme.onSurface,
    };
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
      color: bg,
      child: Text(
        '${line.prefix}${line.text}',
        style: IuiTokens.monoStyle(context, color: fg).copyWith(fontSize: 12.5),
      ),
    );
  }

  List<({String kind, String prefix, String text})> _extractDiffLines(
      Map<String, Object?> file) {
    final out = <({String kind, String prefix, String text})>[];
    final hunks = iuiMapList(file['hunks'], stringKey: 'header');
    if (hunks.isNotEmpty) {
      for (final h in hunks) {
        final hdr = iuiString(h['header']);
        if (hdr.isNotEmpty) out.add((kind: 'hunk', prefix: '', text: hdr));
        final rawLines = h['lines'];
        if (rawLines is List) {
          for (final l in rawLines) {
            _appendRawDiffLine(out, l);
          }
        }
      }
      if (out.isNotEmpty) return out;
    }
    if (file['lines'] is List) {
      for (final l in file['lines'] as List) {
        _appendRawDiffLine(out, l);
      }
      if (out.isNotEmpty) return out;
    }
    final before = file['before']?.toString();
    final after = file['after']?.toString();
    if (before != null || after != null) {
      final aLines = (before ?? '').split('\n');
      final bLines = (after ?? '').split('\n');
      final maxLen = math.max(aLines.length, bLines.length);
      for (var i = 0; i < maxLen; i++) {
        final a = i < aLines.length ? aLines[i] : null;
        final b = i < bLines.length ? bLines[i] : null;
        if (a == b && a != null) {
          out.add((kind: 'context', prefix: '  ', text: a));
        } else {
          if (a != null) out.add((kind: 'remove', prefix: '- ', text: a));
          if (b != null) out.add((kind: 'add', prefix: '+ ', text: b));
        }
      }
    }
    return out;
  }

  void _appendRawDiffLine(
      List<({String kind, String prefix, String text})> out, Object? raw) {
    if (raw is Map) {
      final type = iuiString(raw['type']).toLowerCase();
      final text = '${raw['text'] ?? raw['line'] ?? ''}';
      if (type == 'add' || type == '+') {
        out.add((kind: 'add', prefix: '+ ', text: text));
      } else if (type == 'remove' || type == 'del' || type == '-') {
        out.add((kind: 'remove', prefix: '- ', text: text));
      } else if (type == 'hunk' || type == 'header') {
        out.add((kind: 'hunk', prefix: '', text: text));
      } else {
        out.add((kind: 'context', prefix: '  ', text: text));
      }
      return;
    }
    final s = '$raw';
    if (s.startsWith('@@')) {
      out.add((kind: 'hunk', prefix: '', text: s));
    } else if (s.startsWith('+')) {
      out.add((kind: 'add', prefix: '+ ', text: s.substring(1).trimLeft()));
    } else if (s.startsWith('-')) {
      out.add((kind: 'remove', prefix: '- ', text: s.substring(1).trimLeft()));
    } else {
      out.add((
        kind: 'context',
        prefix: '  ',
        text: s.startsWith(' ') ? s.substring(1) : s,
      ));
    }
  }

  String _shortFileName(String path) {
    final parts = path.split('/');
    return parts.isNotEmpty && parts.last.isNotEmpty ? parts.last : path;
  }

  // --------------------------------------------------------------- Follow-up
  Widget _buildFollowUp(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final items = iuiMapList(widget.root['items'], stringKey: 'title');
    if (items.isEmpty) return _weakFallback(context);

    String statusOf(int index, Map<String, Object?> item) {
      final localDone = widget.stateValues['f_$index'];
      if (localDone == true) return 'done';
      if (localDone == false &&
          iuiString(item['status']).toLowerCase() == 'done') {
        return 'needs-reply';
      }
      final raw = iuiString(item['status']).toLowerCase();
      if (raw.contains('need') || raw.contains('reply') || raw.contains('overdue') || raw.contains('待回')) {
        return 'needs-reply';
      }
      if (raw.contains('wait') || raw.contains('pending') || raw.contains('等')) {
        return 'waiting';
      }
      if (raw.contains('draft') || raw.contains('草稿')) {
        return 'draft-ready';
      }
      if (raw.contains('done') || raw.contains('resolved') || raw.contains('已')) {
        return 'done';
      }
      return 'needs-reply';
    }

    final filtered = <({int index, Map<String, Object?> item, String status})>[];
    for (var i = 0; i < items.length; i++) {
      final st = statusOf(i, items[i]);
      if (_filter != 'all' && _filter != st) continue;
      filtered.add((index: i, item: items[i], status: st));
    }

    const groupOrder = ['needs-reply', 'draft-ready', 'waiting', 'done'];
    String groupTitle(String key) => switch (key) {
          'needs-reply' => mozeT(context, 'Needs your reply', '需我回复'),
          'draft-ready' => mozeT(context, 'Draft ready', '草稿待确认'),
          'waiting' => mozeT(context, 'Waiting on them', '等待对方回复'),
          _ => mozeT(context, 'Handled', '已处理'),
        };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _noticeBanner(
          context,
          mozeT(
            context,
            'Follow-up preview · drafts never send automatically',
            '待回信整理预览 · 不会自动发送消息',
          ),
        ),
        Wrap(
          spacing: 6,
          runSpacing: 4,
          children: [
            _filterChip(context, 'all', mozeT(context, 'All', '全部')),
            _filterChip(context, 'needs-reply',
                mozeT(context, 'Needs reply', '需回复')),
            _filterChip(
                context, 'waiting', mozeT(context, 'Waiting', '等回复')),
            _filterChip(context, 'done', mozeT(context, 'Handled', '已处理')),
          ],
        ),
        const SizedBox(height: 8),
        for (final grp in groupOrder) ...[
          if (filtered.any((e) => e.status == grp)) ...[
            Padding(
              padding: const EdgeInsets.only(top: 6, bottom: 4),
              child: Text(
                '${groupTitle(grp)} (${filtered.where((e) => e.status == grp).length})',
                style: Theme.of(context).textTheme.labelMedium?.copyWith(
                      color: grp == 'needs-reply'
                          ? scheme.primary
                          : scheme.onSurfaceVariant,
                      fontWeight: FontWeight.w700,
                    ),
              ),
            ),
            for (final entry in filtered.where((e) => e.status == grp))
              _followUpRow(context, entry.item, entry.index, entry.status),
          ],
        ],
      ],
    );
  }

  Widget _followUpRow(BuildContext context, Map<String, Object?> item,
      int index, String status) {
    final scheme = Theme.of(context).colorScheme;
    final title =
        _firstNonEmpty([item['title'], item['subject'], item['contact']]);
    final contact = _firstNonEmpty([item['contact'], item['who']]);
    final channel = iuiString(item['channel']);
    final due = _firstNonEmpty(
        [item['due'], item['waitingSince'], item['lastActivity']]);
    final note = _firstNonEmpty([item['note'], item['context']]);
    final draft = _firstNonEmpty([item['draft'], item['suggestedReply']]);
    final prompt = iuiString(item['actionPrompt']);
    final isExpanded = _expandedIndices.contains(index);
    final isDone = status == 'done';

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: () => setState(() {
              if (!_expandedIndices.remove(index)) _expandedIndices.add(index);
            }),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: isDone
                      ? mozeT(context, 'Mark open', '标为未处理')
                      : mozeT(context, 'Mark handled', '标为已处理'),
                  onPressed: widget.previewOnly
                      ? null
                      : () => widget.onStateChanged?.call('f_$index', !isDone),
                  icon: AppIcon(
                    isDone
                        ? Icons.check_circle
                        : Icons.radio_button_unchecked,
                    size: 19,
                    color: isDone ? scheme.success : scheme.onSurfaceVariant,
                  ),
                ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title.isEmpty ? '—' : title,
                          style:
                              Theme.of(context).textTheme.bodyMedium?.copyWith(
                                    fontWeight: FontWeight.w600,
                                    decoration: isDone
                                        ? TextDecoration.lineThrough
                                        : null,
                                  ),
                        ),
                        if (contact.isNotEmpty ||
                            channel.isNotEmpty ||
                            due.isNotEmpty)
                          Text(
                            [contact, channel, due]
                                .where((s) => s.isNotEmpty)
                                .join(' · '),
                            style: Theme.of(context)
                                .textTheme
                                .labelSmall
                                ?.copyWith(color: scheme.onSurfaceVariant),
                          ),
                      ],
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: AppIcon(
                    isExpanded ? Icons.expand_less : Icons.expand_more,
                    size: 18,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          if (isExpanded)
            Padding(
              padding: const EdgeInsets.only(left: 40, top: 4, bottom: 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (note.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Text(note,
                          style: Theme.of(context).textTheme.bodySmall),
                    ),
                  if (draft.isNotEmpty) ...[
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: scheme.surfaceContainerHighest
                            .withValues(alpha: 0.45),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: MozeSelectableText(
                        draft,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                    Wrap(
                      spacing: 8,
                      children: [
                        TextButton.icon(
                          onPressed: () {
                            unawaited(
                                Clipboard.setData(ClipboardData(text: draft)));
                            ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                                SnackBar(
                                    content: Text(
                                        mozeT(context, 'Draft copied', '已复制草稿')),
                                    duration: const Duration(seconds: 2)));
                          },
                          icon: const AppIcon(Icons.copy, size: 15),
                          label: Text(mozeT(context, 'Copy draft', '复制草稿')),
                        ),
                        if (!widget.previewOnly && prompt.isNotEmpty)
                          TextButton(
                            onPressed: () => widget.onPrompt(prompt),
                            child: Text(
                                mozeT(context, 'Refine reply', '继续改写草稿')),
                          ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
  }

  // ----------------------------------------------------------------- Sources
  Widget _buildSources(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final r = widget.root;
    final items = iuiMapList(r['items'], stringKey: 'title');
    if (items.isEmpty) return _weakFallback(context);

    final claim = _firstNonEmpty([r['claim'], r['summary']]);
    final verifiedAt = _firstNonEmpty([r['verifiedAt'], r['asOf']]);

    final hasQuotes =
        items.any((e) => _firstNonEmpty([e['quote'], e['excerpt'], e['snippet']]).isNotEmpty);
    final filtered = <({int index, Map<String, Object?> item})>[];
    for (var i = 0; i < items.length; i++) {
      final hasQ = _firstNonEmpty(
              [items[i]['quote'], items[i]['excerpt'], items[i]['snippet']])
          .isNotEmpty;
      if (_filter == 'quoted' && !hasQ) continue;
      filtered.add((index: i, item: items[i]));
    }
    final visible = _showAll || filtered.length <= 5
        ? filtered
        : filtered.take(5).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (claim.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Text(claim, style: Theme.of(context).textTheme.bodyMedium),
          ),
        if (verifiedAt.isNotEmpty)
          _noticeBanner(
            context,
            '${mozeT(context, 'Checked at', '核对时间')}: $verifiedAt',
          ),
        if (hasQuotes) ...[
          Wrap(
            spacing: 6,
            children: [
              _filterChip(context, 'all', mozeT(context, 'All', '全部')),
              _filterChip(
                  context, 'quoted', mozeT(context, 'With excerpts', '含原文摘录')),
            ],
          ),
          const SizedBox(height: 6),
        ],
        for (var i = 0; i < visible.length; i++) ...[
          if (i > 0)
            Divider(
                height: 12,
                color: scheme.outlineVariant.withValues(alpha: 0.28)),
          _sourceRow(context, visible[i].item, visible[i].index),
        ],
        if (filtered.length > 5)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: () => setState(() => _showAll = !_showAll),
              child: Text(_showAll
                  ? mozeT(context, 'Show fewer sources', '收起更多来源')
                  : mozeT(context, 'Show all ${filtered.length} sources',
                      '展开全部 ${filtered.length} 条来源')),
            ),
          ),
      ],
    );
  }

  Widget _sourceRow(
      BuildContext context, Map<String, Object?> item, int index) {
    final scheme = Theme.of(context).colorScheme;
    final id = _firstNonEmpty([item['id'], item['index']])
        .ifEmpty(() => '${index + 1}');
    final title = _firstNonEmpty([item['title'], item['label'], item['url']])
        .ifEmpty(() => '—');
    final publisher = _firstNonEmpty(
        [item['source'], item['publisher'], item['domain'], item['file']]);
    final date = _firstNonEmpty([item['date'], item['publishedAt']]);
    final quote =
        _firstNonEmpty([item['quote'], item['excerpt'], item['snippet']]);
    final url = iuiString(item['url']);
    final path = iuiString(item['path']);
    final safeWebUrl = url.isNotEmpty ? normalizeExternalUrl(url) : null;
    final verified = item['verified'];
    final isExpanded = _expandedIndices.contains(index);
    final hasDetails =
        quote.isNotEmpty || url.isNotEmpty || path.isNotEmpty || iuiString(item['note']).isNotEmpty;

    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: hasDetails
          ? () => setState(() {
                if (!_expandedIndices.remove(index)) _expandedIndices.add(index);
              })
          : null,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '[$id]',
                  style: Theme.of(context).textTheme.labelMedium?.copyWith(
                        color: scheme.primary,
                        fontWeight: FontWeight.w700,
                      ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: Theme.of(context)
                            .textTheme
                            .bodyMedium
                            ?.copyWith(fontWeight: FontWeight.w600),
                      ),
                      if (publisher.isNotEmpty ||
                          date.isNotEmpty ||
                          verified != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Wrap(
                            spacing: 6,
                            runSpacing: 2,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              if (publisher.isNotEmpty || date.isNotEmpty)
                                Text(
                                  [publisher, date]
                                      .where((s) => s.isNotEmpty)
                                      .join(' · '),
                                  style: Theme.of(context)
                                      .textTheme
                                      .labelSmall
                                      ?.copyWith(
                                          color: scheme.onSurfaceVariant),
                                ),
                              if (verified == true)
                                _pill(
                                    context,
                                    mozeT(context, 'Verified', '已核对'),
                                    fg: scheme.success,
                                    bg: scheme.success.withValues(alpha: 0.14))
                              else if (verified == false)
                                _pill(
                                    context,
                                    mozeT(context, 'Unverified', '未核实'),
                                    fg: scheme.warning,
                                    bg: scheme.warning.withValues(alpha: 0.14)),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
                if (hasDetails)
                  AppIcon(
                    isExpanded ? Icons.expand_less : Icons.expand_more,
                    size: 18,
                    color: scheme.onSurfaceVariant,
                  ),
              ],
            ),
            if (isExpanded && hasDetails)
              Padding(
                padding: const EdgeInsets.only(left: 26, top: 6),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (quote.isNotEmpty)
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: scheme.surfaceContainerHighest
                              .withValues(alpha: 0.45),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: MozeSelectableText(
                          quote,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
                    if (iuiString(item['note']).isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(iuiString(item['note']),
                            style: Theme.of(context).textTheme.bodySmall),
                      ),
                    if (url.isNotEmpty || path.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: MozeSelectableText(
                          url.isNotEmpty ? url : path,
                          style: Theme.of(context)
                              .textTheme
                              .labelSmall
                              ?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                      ),
                    Wrap(
                      spacing: 8,
                      children: [
                        if (!widget.pairedPhone &&
                            !widget.previewOnly &&
                            safeWebUrl != null)
                          TextButton.icon(
                            onPressed: () {
                              unawaited(mozeFrontendChannel.invokeMethod(
                                  'openExternalUrl', {'url': safeWebUrl})
                                  .catchError((_) => null));
                            },
                            icon: const AppIcon(Icons.open_in_new, size: 15),
                            label: Text(mozeT(context, 'Open link', '打开链接')),
                          ),
                        TextButton.icon(
                          onPressed: () {
                            final cite = [
                              title,
                              if (publisher.isNotEmpty) publisher,
                              if (quote.isNotEmpty) quote,
                              if (url.isNotEmpty) url else if (path.isNotEmpty) path,
                            ].join('\n');
                            unawaited(
                                Clipboard.setData(ClipboardData(text: cite)));
                            ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                                SnackBar(
                                    content: Text(mozeT(
                                        context, 'Citation copied', '已复制引用')),
                                    duration: const Duration(seconds: 2)));
                          },
                          icon: const AppIcon(Icons.copy, size: 15),
                          label: Text(mozeT(context, 'Copy citation', '复制引用')),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  // ----------------------------------------------------------------- Helpers
  Widget _filterChip(BuildContext context, String value, String label) {
    return IuiChoice(
      label: Text(label),
      selected: _filter == value,
      onSelected: (_) => setState(() => _filter = value),
    );
  }

  String _firstNonEmpty(List<Object?> candidates) {
    for (final c in candidates) {
      final s = iuiString(c);
      if (s.isNotEmpty) return s;
    }
    return '';
  }

  List<String> _stringList(Object? raw) {
    if (raw is! List) return const [];
    return raw
        .map((e) => iuiString(e))
        .where((s) => s.isNotEmpty)
        .toList();
  }
}

extension _AssistantEmptyFallback on String {
  String ifEmpty(String Function() next) => isEmpty ? next() : this;
}
