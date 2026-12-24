import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../app_icon.dart';
import '../../core/moze_bridge.dart';
import 'iui_spec.dart';
import 'iui_tokens.dart';

/// Category C: Personal Life, Schedule, Habits, Multi-city Weather, Booking Compare,
/// Recipe Scaler + Timers, Bill Split, and Goals/Retrospectives.

class IuiWeekPlanView extends StatefulWidget {
  const IuiWeekPlanView({required this.spec, super.key});
  final Map<String, Object?> spec;

  @override
  State<IuiWeekPlanView> createState() => _IuiWeekPlanViewState();
}

class _IuiWeekPlanViewState extends State<IuiWeekPlanView> {
  int _selectedDay = 0;

  @override
  Widget build(BuildContext context) {
    final days = iuiMapList(widget.spec['days'] ?? widget.spec['items'], stringKey: 'day');
    if (days.isEmpty) {
      return IuiStateView.empty(mozeT(context, 'No schedule days.', '暂无周计划数据。'));
    }
    final scheme = Theme.of(context).colorScheme;
    final idx = _selectedDay.clamp(0, days.length - 1);
    final events = iuiMapList(days[idx]['events'], stringKey: 'title');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        IuiProvenanceCaption(mode: iuiString(widget.spec['mode']).isEmpty ? 'preview' : iuiString(widget.spec['mode'])),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              for (var i = 0; i < days.length; i++)
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: IuiQuietChip(
                    dense: true,
                    label: iuiString(days[i]['day']),
                    selected: i == idx,
                    dotColor: days[i]['conflict'] == true
                        ? IuiTokens.semanticInk(context, 'error')
                        : null,
                    onTap: () => setState(() => _selectedDay = i),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        if (events.isEmpty)
          IuiStateView.empty(mozeT(context, 'No events scheduled.', '当天暂无安排。'))
        else
          for (var i = 0; i < events.length; i++) ...[
            if (i > 0) const IuiDivider(height: 12),
            () {
              final e = events[i];
              final conflict = e['status'] == 'conflict' || e['conflict'] == true;
              final color = conflict
                  ? IuiTokens.semanticInk(context, 'error')
                  : scheme.onSurfaceVariant;
              return Container(
                padding: const EdgeInsets.only(left: 10),
                decoration: BoxDecoration(
                  border: Border(
                    left: BorderSide(
                      color: conflict ? color : IuiTokens.hairline(scheme),
                      width: conflict ? 2.5 : 1.5,
                    ),
                  ),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: 58,
                      child: Text(iuiString(e['time']), style: IuiTokens.metaStyle(context, color: conflict ? color : null)),
                    ),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            iuiString(e['title']),
                            style: IuiTokens.bodyStyle(context).copyWith(fontWeight: FontWeight.w500),
                          ),
                          if (iuiString(e['note']).isNotEmpty)
                            Text(iuiString(e['note']), style: IuiTokens.metaStyle(context, color: conflict ? color : null)),
                        ],
                      ),
                    ),
                  ],
                ),
              );
            }(),
          ],
      ],
    );
  }
}

class IuiHabitTrackerView extends StatefulWidget {
  const IuiHabitTrackerView({required this.spec, this.readOnly = false, super.key});
  final Map<String, Object?> spec;
  final bool readOnly;

  @override
  State<IuiHabitTrackerView> createState() => _IuiHabitTrackerViewState();
}

class _IuiHabitTrackerViewState extends State<IuiHabitTrackerView> {
  final Map<String, bool> _overrides = {};

  @override
  Widget build(BuildContext context) {
    final habits = iuiMapList(widget.spec['habits'] ?? widget.spec['items'], stringKey: 'label');
    if (habits.isEmpty) {
      return IuiStateView.empty(mozeT(context, 'No habits tracked.', '暂无习惯记录。'));
    }
    final scheme = Theme.of(context).colorScheme;
    final okColor = IuiTokens.semanticInk(context, 'ok');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < habits.length; i++) ...[
          if (i > 0) const IuiDivider(height: 14),
          () {
            final h = habits[i];
            final days = (h['week'] as List?)?.map((e) => e == true || e == 1).toList() ?? const [];
            final streak = (iuiAsFiniteDouble(h['streak']) ?? 0).round();
            final todayKey = '$i-today';
            final doneToday = _overrides[todayKey] ?? (h['doneToday'] == true);
            return Row(
              children: [
                IconButton(
                  tooltip: doneToday
                      ? mozeT(context, 'Undo today', '取消今日打卡')
                      : mozeT(context, 'Complete today', '标记今日完成'),
                  visualDensity: VisualDensity.compact,
                  onPressed: widget.readOnly
                      ? null
                      : () => setState(() => _overrides[todayKey] = !doneToday),
                  icon: AppIcon(
                    doneToday ? Icons.check_circle : Icons.radio_button_unchecked,
                    size: 20,
                    color: doneToday ? okColor : scheme.onSurfaceVariant,
                  ),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(iuiString(h['label']), style: IuiTokens.bodyStyle(context).copyWith(fontWeight: FontWeight.w500)),
                      Text(
                        mozeT(context, '$streak day streak', '连续 $streak 天'),
                        style: IuiTokens.metaStyle(context),
                      ),
                    ],
                  ),
                ),
                Row(
                  children: [
                    for (var d = 0; d < days.length; d++)
                      Container(
                        width: 8,
                        height: 8,
                        margin: const EdgeInsets.only(left: 4),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: (d == days.length - 1 ? doneToday : days[d])
                              ? okColor
                              : IuiTokens.softSurface(scheme),
                        ),
                      ),
                  ],
                ),
              ],
            );
          }(),
        ],
      ],
    );
  }
}

class IuiWeatherCompareView extends StatelessWidget {
  const IuiWeatherCompareView({required this.spec, super.key});
  final Map<String, Object?> spec;

  @override
  Widget build(BuildContext context) {
    final cities = iuiMapList(spec['cities'] ?? spec['items'], stringKey: 'city');
    if (cities.isEmpty) {
      return IuiStateView.empty(mozeT(context, 'No cities to compare.', '暂无多城市天气数据。'));
    }
    final lo = cities.map((c) => iuiAsFiniteDouble(c['lo'] ?? c['temp']) ?? 0).reduce(math.min);
    final hi = cities.map((c) => iuiAsFiniteDouble(c['hi'] ?? c['temp']) ?? 1).reduce(math.max);
    final span = math.max(1.0, hi - lo);
    final dark = IuiTokens.isDark(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        IuiProvenanceCaption(
          source: iuiString(spec['source']),
          mode: iuiString(spec['mode']).isEmpty ? 'simulated' : iuiString(spec['mode']),
        ),
        for (var i = 0; i < cities.length; i++) ...[
          if (i > 0) const IuiDivider(height: 14),
          () {
            final c = cities[i];
            final temp = iuiAsFiniteDouble(c['temp']) ?? 0;
            final cLo = iuiAsFiniteDouble(c['lo']) ?? temp;
            final cHi = iuiAsFiniteDouble(c['hi']) ?? temp;
            return Row(
              children: [
                SizedBox(
                  width: 78,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(iuiString(c['city'] ?? c['location']), style: IuiTokens.bodyStyle(context).copyWith(fontWeight: FontWeight.w600)),
                      Text(iuiString(c['condition']), style: IuiTokens.metaStyle(context)),
                    ],
                  ),
                ),
                Text('${IuiFormat.number(cLo)}°', style: IuiTokens.metaStyle(context)),
                const SizedBox(width: 8),
                Expanded(
                  child: LayoutBuilder(builder: (context, cons) {
                    final left = ((cLo - lo) / span).clamp(0.0, 1.0) * cons.maxWidth;
                    final width = math.max(6.0, ((cHi - cLo) / span).clamp(0.0, 1.0) * cons.maxWidth);
                    return Container(
                      height: 5,
                      decoration: BoxDecoration(
                        color: IuiTokens.softSurface(Theme.of(context).colorScheme),
                        borderRadius: BorderRadius.circular(3),
                      ),
                      child: Stack(
                        children: [
                          Positioned(
                            left: left,
                            width: width,
                            top: 0,
                            bottom: 0,
                            child: Container(
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(3),
                                gradient: LinearGradient(colors: [
                                  IuiTokens.temperatureColor(cLo, dark: dark),
                                  IuiTokens.temperatureColor(cHi, dark: dark),
                                ]),
                              ),
                            ),
                          ),
                        ],
                      ),
                    );
                  }),
                ),
                const SizedBox(width: 8),
                Text('${IuiFormat.number(cHi)}°', style: IuiTokens.metricStyle(context).copyWith(fontSize: 14)),
              ],
            );
          }(),
        ],
      ],
    );
  }
}

class IuiBookingCompareView extends StatefulWidget {
  const IuiBookingCompareView({required this.spec, super.key});
  final Map<String, Object?> spec;

  @override
  State<IuiBookingCompareView> createState() => _IuiBookingCompareViewState();
}

class _IuiBookingCompareViewState extends State<IuiBookingCompareView> {
  String _sortBy = 'price';

  @override
  Widget build(BuildContext context) {
    final options = List<Map<String, Object?>>.from(
      iuiMapList(widget.spec['options'] ?? widget.spec['items'], stringKey: 'title'),
    );
    if (options.isEmpty) {
      return IuiStateView.empty(mozeT(context, 'No booking options.', '暂无对比方案。'));
    }
    options.sort((a, b) {
      if (_sortBy == 'duration') {
        return (iuiAsFiniteDouble(a['durationMin']) ?? 9999)
            .compareTo(iuiAsFiniteDouble(b['durationMin']) ?? 9999);
      }
      return (iuiAsFiniteDouble(a['price']) ?? 9e9)
          .compareTo(iuiAsFiniteDouble(b['price']) ?? 9e9);
    });
    final currency = iuiString(widget.spec['currency']).isEmpty ? '¥' : iuiString(widget.spec['currency']);
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        IuiProvenanceCaption(mode: 'simulated', extra: iuiString(widget.spec['route'])),
        Wrap(
          spacing: 6,
          children: [
            IuiQuietChip(
              dense: true,
              label: mozeT(context, 'Lowest price', '按价格'),
              selected: _sortBy == 'price',
              onTap: () => setState(() => _sortBy = 'price'),
            ),
            IuiQuietChip(
              dense: true,
              label: mozeT(context, 'Fastest', '按时长'),
              selected: _sortBy == 'duration',
              onTap: () => setState(() => _sortBy = 'duration'),
            ),
          ],
        ),
        const SizedBox(height: 8),
        for (var i = 0; i < options.length; i++) ...[
          if (i > 0) const IuiDivider(height: 14),
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(iuiString(options[i]['title']), style: IuiTokens.bodyStyle(context).copyWith(fontWeight: FontWeight.w600)),
                    Text(
                      [
                        iuiString(options[i]['time']),
                        iuiString(options[i]['duration']),
                        iuiString(options[i]['stops']),
                      ].where((s) => s.isNotEmpty).join(' · '),
                      style: IuiTokens.metaStyle(context),
                    ),
                  ],
                ),
              ),
              Text(
                IuiFormat.money(iuiAsFiniteDouble(options[i]['price']) ?? 0, currency),
                style: IuiTokens.metricStyle(context, color: i == 0 ? scheme.onSurface : scheme.onSurfaceVariant),
              ),
            ],
          ),
        ],
      ],
    );
  }
}

class IuiRecipeView extends StatefulWidget {
  const IuiRecipeView({required this.spec, this.readOnly = false, super.key});
  final Map<String, Object?> spec;
  final bool readOnly;

  @override
  State<IuiRecipeView> createState() => _IuiRecipeViewState();
}

class _IuiRecipeViewState extends State<IuiRecipeView> {
  late double _servings;
  late double _baseServings;
  final Set<int> _doneSteps = {};
  int? _timerSec;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _baseServings = math.max(1.0, iuiAsFiniteDouble(widget.spec['servings']) ?? 2.0);
    _servings = _baseServings;
  }

  void _startTimer(int seconds) {
    _timer?.cancel();
    setState(() => _timerSec = seconds);
    _timer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) {
        t.cancel();
        return;
      }
      if ((_timerSec ?? 0) <= 1) {
        t.cancel();
        setState(() => _timerSec = 0);
      } else {
        setState(() => _timerSec = (_timerSec ?? 1) - 1);
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ingredients = iuiMapList(widget.spec['ingredients'], stringKey: 'name');
    final steps = iuiMapList(widget.spec['steps'], stringKey: 'text');
    final ratio = _servings / _baseServings;
    final scheme = Theme.of(context).colorScheme;
    final ok = IuiTokens.semanticInk(context, 'ok');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        IuiQuietSlider(
          label: mozeT(context, 'Servings', '份数'),
          value: _servings,
          valueText: '${IuiFormat.number(_servings)} ${mozeT(context, "ppl", "人")}',
          min: 1,
          max: 12,
          divisions: 11,
          onChanged: widget.readOnly ? null : (v) => setState(() => _servings = v),
        ),
        if (ingredients.isNotEmpty) ...[
          const SizedBox(height: 6),
          for (final ing in ingredients)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(
                children: [
                  Expanded(child: Text(iuiString(ing['name']), style: IuiTokens.bodyStyle(context).copyWith(fontSize: 14.5))),
                  Text(
                    () {
                      final qty = iuiAsFiniteDouble(ing['qty'] ?? ing['amount']);
                      final unit = iuiString(ing['unit']);
                      if (qty == null) return unit;
                      return IuiFormat.unit(qty * ratio, unit);
                    }(),
                    style: IuiTokens.metricStyle(context).copyWith(fontSize: 14.5),
                  ),
                ],
              ),
            ),
        ],
        if (steps.isNotEmpty) ...[
          const IuiDivider(height: 18),
          for (var i = 0; i < steps.length; i++)
            InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: widget.readOnly
                  ? null
                  : () => setState(() {
                        if (!_doneSteps.remove(i)) _doneSteps.add(i);
                      }),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 5),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    AppIcon(
                      _doneSteps.contains(i) ? Icons.check_circle : Icons.radio_button_unchecked,
                      size: 18,
                      color: _doneSteps.contains(i) ? ok : scheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        iuiString(steps[i]['text']),
                        style: IuiTokens.bodyStyle(context).copyWith(
                          fontSize: 14.5,
                          decoration: _doneSteps.contains(i) ? TextDecoration.lineThrough : null,
                          color: _doneSteps.contains(i) ? scheme.onSurfaceVariant : scheme.onSurface,
                        ),
                      ),
                    ),
                    if (iuiAsFiniteDouble(steps[i]['timerSec']) != null && !widget.readOnly)
                      TextButton(
                        onPressed: () => _startTimer(iuiAsFiniteDouble(steps[i]['timerSec'])!.round()),
                        child: Text('${(iuiAsFiniteDouble(steps[i]['timerSec'])! / 60).round()}m'),
                      ),
                  ],
                ),
              ),
            ),
        ],
        if (_timerSec != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Row(
              children: [
                Text(
                  '${mozeT(context, "Timer", "计时")}  ${(_timerSec! ~/ 60).toString().padLeft(2, "0")}:${(_timerSec! % 60).toString().padLeft(2, "0")}',
                  style: IuiTokens.metricStyle(context),
                ),
                const Spacer(),
                TextButton(
                  onPressed: () {
                    _timer?.cancel();
                    setState(() => _timerSec = null);
                  },
                  child: Text(mozeT(context, 'Stop', '停止')),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class IuiGoalReviewView extends StatelessWidget {
  const IuiGoalReviewView({required this.spec, super.key});
  final Map<String, Object?> spec;

  @override
  Widget build(BuildContext context) {
    final goals = iuiMapList(spec['goals'] ?? spec['items'], stringKey: 'title');
    if (goals.isEmpty) {
      return IuiStateView.empty(mozeT(context, 'No goals listed.', '暂无目标条目。'));
    }
    final scheme = Theme.of(context).colorScheme;
    final accent = IuiTokens.dataPalette(scheme).first;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < goals.length; i++) ...[
          if (i > 0) const IuiDivider(height: 16),
          () {
            final g = goals[i];
            final pct = (iuiAsFiniteDouble(g['progress']) ?? 0).clamp(0.0, 100.0);
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(iuiString(g['title']), style: IuiTokens.bodyStyle(context).copyWith(fontWeight: FontWeight.w600)),
                    ),
                    Text('${pct.round()}%', style: IuiTokens.metricStyle(context).copyWith(fontSize: 14)),
                  ],
                ),
                const SizedBox(height: 6),
                ClipRRect(
                  borderRadius: BorderRadius.circular(3),
                  child: LinearProgressIndicator(
                    value: pct / 100.0,
                    minHeight: 4,
                    color: accent,
                    backgroundColor: IuiTokens.softSurface(scheme),
                  ),
                ),
                if (iuiString(g['reflection'] ?? g['note']).isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 5),
                    child: Text(iuiString(g['reflection'] ?? g['note']), style: IuiTokens.metaStyle(context)),
                  ),
              ],
            );
          }(),
        ],
      ],
    );
  }
}
