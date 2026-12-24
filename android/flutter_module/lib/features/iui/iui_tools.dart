import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../app_icon.dart';
import '../../core/moze_bridge.dart';
import 'iui_compiler.dart';
import 'iui_spec.dart';
import 'iui_tokens.dart';

/// Category G: Interactive Micro-Tools
/// Unit Converter, Date Calculator, Multi-Timezone Comparator, Conditional Form,
/// Multi-Step Wizard, and Real Countdown/Rhythm Timer.

class IuiUnitConverterView extends StatefulWidget {
  const IuiUnitConverterView({required this.spec, super.key});
  final Map<String, Object?> spec;

  @override
  State<IuiUnitConverterView> createState() => _IuiUnitConverterViewState();
}

class _IuiUnitConverterViewState extends State<IuiUnitConverterView> {
  static const Map<String, Map<String, double>> _tables = {
    'length': {'mm': 0.001, 'cm': 0.01, 'm': 1, 'km': 1000, 'in': 0.0254, 'ft': 0.3048, 'mi': 1609.344},
    'mass': {'g': 0.001, 'kg': 1, 'lb': 0.453592, 'oz': 0.0283495},
    'data': {'KB': 1, 'MB': 1024, 'GB': 1048576, 'TB': 1073741824},
    'speed': {'m/s': 1, 'km/h': 1 / 3.6, 'mph': 0.44704},
    'volume': {'mL': 0.001, 'L': 1, 'cup': 0.236588, 'gal': 3.78541},
  };

  late String _category;
  late String _from;
  late String _to;
  late double _value;

  @override
  void initState() {
    super.initState();
    final rawCat = iuiString(widget.spec['category']).toLowerCase();
    _category = (_tables.containsKey(rawCat) || rawCat == 'temperature') ? rawCat : 'length';
    final units = _category == 'temperature' ? ['°C', '°F', 'K'] : _tables[_category]!.keys.toList();
    _from = units.contains(iuiString(widget.spec['from'])) ? iuiString(widget.spec['from']) : units.first;
    _to = units.contains(iuiString(widget.spec['to']))
        ? iuiString(widget.spec['to'])
        : units[units.length > 1 ? 1 : 0];
    _value = iuiAsFiniteDouble(widget.spec['value']) ?? (_category == 'temperature' ? 20 : 10);
  }

  double _convert(double v) {
    if (_category == 'temperature') {
      final c = switch (_from) {
        '°F' => (v - 32) * 5 / 9,
        'K' => v - 273.15,
        _ => v,
      };
      return switch (_to) {
        '°F' => c * 9 / 5 + 32,
        'K' => c + 273.15,
        _ => c,
      };
    }
    final map = _tables[_category]!;
    return (v * map[_from]!) / map[_to]!;
  }

  @override
  Widget build(BuildContext context) {
    final units = _category == 'temperature' ? ['°C', '°F', 'K'] : _tables[_category]!.keys.toList();
    final result = _convert(_value);
    final min = _category == 'temperature' ? -40.0 : 0.0;
    final max = _category == 'temperature' ? 120.0 : (iuiAsFiniteDouble(widget.spec['max']) ?? 200.0);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 6,
          runSpacing: 4,
          children: [
            for (final u in units)
              IuiQuietChip(
                dense: true,
                label: u,
                selected: _from == u,
                onTap: () => setState(() => _from = u),
              ),
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 4, vertical: 6),
              child: Text('→'),
            ),
            for (final u in units)
              IuiQuietChip(
                dense: true,
                label: u,
                selected: _to == u,
                onTap: () => setState(() => _to = u),
              ),
          ],
        ),
        const SizedBox(height: 8),
        IuiQuietSlider(
          label: _from,
          value: _value,
          valueText: IuiFormat.unit(_value, _from),
          min: min,
          max: max,
          onChanged: (v) => setState(() => _value = v),
        ),
        const SizedBox(height: 4),
        Row(
          children: [
            Text(
              '${IuiFormat.unit(_value, _from)}  =  ',
              style: IuiTokens.bodyStyle(context, muted: true),
            ),
            Expanded(
              child: Text(
                IuiFormat.unit(result, _to, maxDecimals: 3),
                style: IuiTokens.heroNumberStyle(context).copyWith(fontSize: 22),
              ),
            ),
            IconButton(
              tooltip: mozeT(context, 'Swap units', '交换单位'),
              onPressed: () => setState(() {
                final tmp = _from;
                _from = _to;
                _to = tmp;
              }),
              icon: const AppIcon(Icons.swap_horiz, size: 18),
            ),
          ],
        ),
      ],
    );
  }
}

class IuiDateCalcView extends StatefulWidget {
  const IuiDateCalcView({required this.spec, super.key});
  final Map<String, Object?> spec;

  @override
  State<IuiDateCalcView> createState() => _IuiDateCalcViewState();
}

class _IuiDateCalcViewState extends State<IuiDateCalcView> {
  late DateTime _base;
  late double _days;

  @override
  void initState() {
    super.initState();
    _base = DateTime.tryParse(iuiString(widget.spec['startDate'])) ?? DateTime(2026, 12, 22);
    _days = iuiAsFiniteDouble(widget.spec['days']) ?? 14;
  }

  int _workdays(DateTime start, int count) {
    final step = count >= 0 ? 1 : -1;
    var cur = start;
    var w = 0;
    for (var i = 0; i < count.abs(); i++) {
      cur = cur.add(Duration(days: step));
      if (cur.weekday <= 5) w++;
    }
    return w;
  }

  String _fmt(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, "0")}-${d.day.toString().padLeft(2, "0")}';

  @override
  Widget build(BuildContext context) {
    final offset = _days.round();
    final target = _base.add(Duration(days: offset));
    final workdays = _workdays(_base, offset);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        IuiQuietSlider(
          label: mozeT(context, 'Offset days', '增减天数'),
          value: _days,
          valueText: '${offset >= 0 ? "+" : ""}$offset d',
          min: -60,
          max: 120,
          divisions: 180,
          onChanged: (v) => setState(() => _days = v),
        ),
        const SizedBox(height: 6),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text('${mozeT(context, "From", "起始")} ${_fmt(_base)}', style: IuiTokens.metaStyle(context)),
            Text(_fmt(target), style: IuiTokens.metricStyle(context)),
          ],
        ),
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(
            mozeT(context, '$workdays weekdays (Mon–Fri)', '含约 $workdays 个工作日（不含节假日调休）'),
            style: IuiTokens.metaStyle(context),
          ),
        ),
      ],
    );
  }
}

class IuiTimezoneView extends StatefulWidget {
  const IuiTimezoneView({required this.spec, super.key});
  final Map<String, Object?> spec;

  @override
  State<IuiTimezoneView> createState() => _IuiTimezoneViewState();
}

class _IuiTimezoneViewState extends State<IuiTimezoneView> {
  double _utcHour = 6.0;

  @override
  void initState() {
    super.initState();
    _utcHour = iuiAsFiniteDouble(widget.spec['utcHour']) ?? 6.0;
  }

  @override
  Widget build(BuildContext context) {
    final zones = iuiMapList(widget.spec['zones'], stringKey: 'city');
    final list = zones.isNotEmpty
        ? zones
        : const [
            {'city': 'London', 'offset': 0},
            {'city': 'New York', 'offset': -5},
            {'city': 'San Francisco', 'offset': -8},
            {'city': 'Shanghai', 'offset': 8},
            {'city': 'Tokyo', 'offset': 9},
          ];
    final baseMinutes = (_utcHour * 60).round();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        IuiQuietSlider(
          label: 'UTC',
          value: _utcHour,
          valueText: IuiFormat.clock(baseMinutes),
          min: 0,
          max: 23.5,
          divisions: 47,
          onChanged: (v) => setState(() => _utcHour = v),
        ),
        const SizedBox(height: 6),
        for (var i = 0; i < list.length; i++) ...[
          if (i > 0) const IuiDivider(height: 12),
          () {
            final off = iuiAsFiniteDouble(list[i]['offset']) ?? 0;
            final localMin = baseMinutes + (off * 60).round();
            final wrappedHour = ((localMin % 1440) + 1440) % 1440 ~/ 60;
            final inWorkHours = wrappedHour >= 9 && wrappedHour < 18;
            return Row(
              children: [
                Expanded(
                  child: Text(
                    '${iuiString(list[i]['city'])}  (UTC${off >= 0 ? "+" : ""}${IuiFormat.number(off)})',
                    style: IuiTokens.bodyStyle(context).copyWith(fontSize: 14.5),
                  ),
                ),
                if (inWorkHours)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: IuiMetaTag(mozeT(context, 'Work', '工作时段'), tone: 'ok'),
                  ),
                Text(IuiFormat.clock(localMin), style: IuiTokens.metricStyle(context)),
              ],
            );
          }(),
        ],
      ],
    );
  }
}

class IuiDynamicFormView extends StatefulWidget {
  const IuiDynamicFormView({
    required this.spec,
    this.readOnly = false,
    this.onSubmit,
    super.key,
  });

  final Map<String, Object?> spec;
  final bool readOnly;
  final ValueChanged<Map<String, Object?>>? onSubmit;

  @override
  State<IuiDynamicFormView> createState() => _IuiDynamicFormViewState();
}

class _IuiDynamicFormViewState extends State<IuiDynamicFormView> {
  final Map<String, Object?> _values = {};
  bool _submitted = false;

  @override
  void initState() {
    super.initState();
    for (final f in iuiMapList(widget.spec['fields'], stringKey: 'id')) {
      final id = iuiString(f['id']);
      if (id.isEmpty) continue;
      if (f['value'] != null) {
        _values[id] = f['value'];
      } else if (f['type'] == 'switch' || f['type'] == 'bool') {
        _values[id] = false;
      } else if (f['options'] is List && (f['options'] as List).isNotEmpty) {
        _values[id] = '${(f['options'] as List).first}';
      } else {
        _values[id] = '';
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final fields = iuiMapList(widget.spec['fields'], stringKey: 'id');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const IuiProvenanceCaption(mode: 'preview'),
        for (final f in fields)
          () {
            final when = iuiString(f['when']);
            if (when.isNotEmpty) {
              final compiled = IuiExprCompiler.compile(when);
              if (compiled.isValid && !compiled.evalBool(_values)) {
                return const SizedBox.shrink();
              }
            }
            final id = iuiString(f['id']);
            final label = iuiString(f['label']).isEmpty ? id : iuiString(f['label']);
            final type = iuiString(f['type']).toLowerCase();
            if (type == 'switch' || type == 'bool') {
              return SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(label, style: IuiTokens.bodyStyle(context).copyWith(fontSize: 14.5)),
                value: _values[id] == true,
                onChanged: widget.readOnly ? null : (v) => setState(() => _values[id] = v),
              );
            }
            if (type == 'select' && f['options'] is List) {
              final opts = (f['options'] as List).map((e) => '$e').toList();
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(label, style: IuiTokens.metaStyle(context)),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 6,
                      children: [
                        for (final o in opts)
                          IuiQuietChip(
                            dense: true,
                            label: o,
                            selected: '${_values[id]}' == o,
                            onTap: widget.readOnly ? null : () => setState(() => _values[id] = o),
                          ),
                      ],
                    ),
                  ],
                ),
              );
            }
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: TextFormField(
                enabled: !widget.readOnly,
                initialValue: '${_values[id] ?? ""}',
                decoration: InputDecoration(labelText: label),
                onChanged: (v) => _values[id] = v,
              ),
            );
          }(),
        const SizedBox(height: 10),
        if (!widget.readOnly)
          Align(
            alignment: Alignment.centerLeft,
            child: FilledButton.tonal(
              onPressed: () {
                setState(() => _submitted = true);
                widget.onSubmit?.call(Map<String, Object?>.from(_values));
              },
              child: Text(iuiString(widget.spec['submitLabel']).isEmpty
                  ? mozeT(context, 'Preview values', '预览结果')
                  : iuiString(widget.spec['submitLabel'])),
            ),
          ),
        if (_submitted)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: IuiMetaTag(mozeT(context, 'Saved locally (preview)', '已本地暂存（未发送）'), tone: 'ok'),
          ),
      ],
    );
  }
}

class IuiWizardView extends StatefulWidget {
  const IuiWizardView({required this.spec, this.readOnly = false, super.key});
  final Map<String, Object?> spec;
  final bool readOnly;

  @override
  State<IuiWizardView> createState() => _IuiWizardViewState();
}

class _IuiWizardViewState extends State<IuiWizardView> {
  int _step = 0;

  @override
  Widget build(BuildContext context) {
    final steps = iuiMapList(widget.spec['steps'], stringKey: 'title');
    if (steps.isEmpty) {
      return IuiStateView.empty(mozeT(context, 'No wizard steps.', '暂无向导步骤。'));
    }
    final idx = _step.clamp(0, steps.length - 1);
    final scheme = Theme.of(context).colorScheme;
    final accent = IuiTokens.dataPalette(scheme).first;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            for (var i = 0; i < steps.length; i++) ...[
              if (i > 0)
                Expanded(
                  child: Container(
                    height: 2,
                    color: i <= idx ? accent : IuiTokens.softSurface(scheme),
                  ),
                ),
              Container(
                width: 22,
                height: 22,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: i <= idx ? accent : IuiTokens.softSurface(scheme),
                ),
                child: Text(
                  '${i + 1}',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: i <= idx ? Colors.white : scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 12),
        Text(iuiString(steps[idx]['title']), style: IuiTokens.subtitleStyle(context)),
        const SizedBox(height: 4),
        Text(iuiString(steps[idx]['body'] ?? steps[idx]['text']), style: IuiTokens.bodyStyle(context, muted: true)),
        const SizedBox(height: 10),
        Row(
          children: [
            TextButton(
              onPressed: idx > 0 ? () => setState(() => _step = idx - 1) : null,
              child: Text(mozeT(context, 'Back', '上一步')),
            ),
            const Spacer(),
            if (idx < steps.length - 1)
              FilledButton.tonal(
                onPressed: widget.readOnly ? null : () => setState(() => _step = idx + 1),
                child: Text(mozeT(context, 'Next', '下一步')),
              )
            else
              IuiMetaTag(mozeT(context, 'Ready to confirm', '已完成预览'), tone: 'ok'),
          ],
        ),
      ],
    );
  }
}

class IuiTimerView extends StatefulWidget {
  const IuiTimerView({required this.spec, super.key});
  final Map<String, Object?> spec;

  @override
  State<IuiTimerView> createState() => _IuiTimerViewState();
}

class _IuiTimerViewState extends State<IuiTimerView> {
  late int _initialSec;
  late int _remaining;
  bool _running = false;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _initialSec = (iuiAsFiniteDouble(widget.spec['seconds']) ?? 1500).round().clamp(1, 36000);
    _remaining = _initialSec;
  }

  void _toggle() {
    if (_running) {
      _timer?.cancel();
      setState(() => _running = false);
      return;
    }
    setState(() => _running = true);
    _timer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) {
        t.cancel();
        return;
      }
      if (_remaining <= 1) {
        t.cancel();
        setState(() {
          _remaining = 0;
          _running = false;
        });
      } else {
        setState(() => _remaining--);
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
    final mm = (_remaining ~/ 60).toString().padLeft(2, '0');
    final ss = (_remaining % 60).toString().padLeft(2, '0');
    final frac = _initialSec == 0 ? 0.0 : (1 - _remaining / _initialSec).clamp(0.0, 1.0);
    final scheme = Theme.of(context).colorScheme;
    final accent = IuiTokens.dataPalette(scheme).first;
    final presets = (widget.spec['presets'] as List?)?.whereType<num>().toList() ?? const [300, 900, 1500];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Text('$mm:$ss', style: IuiTokens.heroNumberStyle(context).copyWith(fontSize: 34)),
            const SizedBox(width: 12),
            Text(iuiString(widget.spec['label']), style: IuiTokens.metaStyle(context)),
          ],
        ),
        const SizedBox(height: 8),
        ClipRRect(
          borderRadius: BorderRadius.circular(3),
          child: LinearProgressIndicator(
            value: frac,
            minHeight: 4,
            color: accent,
            backgroundColor: IuiTokens.softSurface(scheme),
          ),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            IuiQuietChip(
              dense: true,
              leading: AppIcon(_running ? Icons.pause : Icons.play_arrow, size: 16),
              label: _running
                  ? mozeT(context, 'Pause', '暂停')
                  : mozeT(context, 'Start', '开始'),
              selected: _running,
              onTap: _toggle,
            ),
            TextButton(
              onPressed: () {
                _timer?.cancel();
                setState(() {
                  _running = false;
                  _remaining = _initialSec;
                });
              },
              child: Text(mozeT(context, 'Reset', '重置')),
            ),
            for (final p in presets)
              IuiQuietChip(
                dense: true,
                label: '${(p / 60).round()}m',
                selected: _initialSec == p.round(),
                onTap: () {
                  _timer?.cancel();
                  setState(() {
                    _running = false;
                    _initialSec = p.round();
                    _remaining = _initialSec;
                  });
                },
              ),
          ],
        ),
      ],
    );
  }
}
