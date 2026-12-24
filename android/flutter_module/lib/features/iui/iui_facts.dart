import 'dart:math' as math;

import 'package:fl_clash/ui/color.dart';
import 'package:material_ui/material_ui.dart';

import '../../app_icon.dart';
import '../../core/moze_bridge.dart';
import 'iui_choice.dart';
import 'iui_spec.dart';
import 'iui_tokens.dart';

class IuiFactsView extends StatefulWidget {
  const IuiFactsView({
    required this.kind,
    required this.root,
    required this.previewOnly,
    required this.onPrompt,
    super.key,
  });

  final String kind;
  final Map<String, Object?> root;
  final bool previewOnly;
  final ValueChanged<String> onPrompt;

  @override
  State<IuiFactsView> createState() => _IuiFactsViewState();
}

class _IuiFactsViewState extends State<IuiFactsView> {
  bool _expandedAll = false;
  final Set<int> _expandedRows = <int>{};
  final Map<int, String> _selectedSlots = <int, String>{};

  @override
  Widget build(BuildContext context) {
    return switch (widget.kind) {
      'weather' => _buildWeather(context),
      'finance' => _buildFinance(context),
      'sports' => _buildSports(context),
      'shopping' => _buildShopping(context),
      'restaurant' => _buildRestaurant(context),
      _ => _weakFallback(context),
    };
  }

  Widget _provenanceBar(BuildContext context, {List<String> extra = const []}) {
    final parts = <String>[
      for (final e in extra)
        if (e.trim().isNotEmpty) e.trim(),
      if (iuiString(widget.root['source']).isNotEmpty)
        iuiString(widget.root['source']),
      if (_givenTime(widget.root).isNotEmpty) _givenTime(widget.root),
    ];
    if (parts.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text(
        parts.join(' · '),
        style: IuiTokens.metaStyle(context),
      ),
    );
  }

  String _givenTime(Map<String, Object?> m) {
    for (final k in ['asOf', 'updatedAt', 'observedAt', 'time', 'date']) {
      final v = iuiString(m[k]);
      if (v.isNotEmpty) return v;
    }
    return '';
  }

  Widget _weakFallback(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final captionShown = iuiString(widget.root['caption']);
    final text = iuiString(widget.root['fallback_text'])
        .ifEmpty(() => iuiString(widget.root['note']))
        .ifEmpty(() => iuiString(widget.root['text']))
        .ifEmpty(() => iuiString(widget.root['summary']));
    if (text.isNotEmpty && text != captionShown) {
      return Text(text, style: Theme.of(context).textTheme.bodyMedium);
    }
    if (captionShown.isNotEmpty) return const SizedBox.shrink();
    return Text(
      mozeT(context, 'No details provided in this card.', '这张卡片暂无可展示的详细信息。'),
      style: Theme.of(context)
          .textTheme
          .bodySmall
          ?.copyWith(color: scheme.onSurfaceVariant),
    );
  }

  // ----------------------------------------------------------------- Weather
  Widget _buildWeather(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final r = widget.root;
    final location = iuiString(r['location']);
    final condition = iuiString(r['condition']);
    final unit = iuiString(r['unit']);
    final tempStr = _formatTemp(r['temp'], unit);
    final feelsStr = _formatTemp(r['feelsLike'], unit);
    final humidity = iuiString(r['humidity']);
    final wind = iuiString(r['wind']);
    final aqi = iuiString(r['aqi']);
    final hours = iuiMapList(r['hours'], stringKey: 'time');
    final days = iuiMapList(r['days'], stringKey: 'day');
    final note = iuiString(r['note']);

    if (location.isEmpty &&
        condition.isEmpty &&
        tempStr.isEmpty &&
        hours.isEmpty &&
        days.isEmpty) {
      return _weakFallback(context);
    }

    final dayNums = <double>[
      for (final d in days) ...[
        if (iuiAsFiniteDouble(d['lo']) != null) iuiAsFiniteDouble(d['lo'])!,
        if (iuiAsFiniteDouble(d['hi']) != null) iuiAsFiniteDouble(d['hi'])!,
      ]
    ];
    final minAll = dayNums.isEmpty ? 0.0 : dayNums.reduce(math.min);
    final maxAll = dayNums.isEmpty ? 1.0 : dayNums.reduce(math.max);
    final visibleDays = _expandedAll || days.length <= 5 ? days : days.take(5).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _provenanceBar(context, extra: [if (location.isNotEmpty) location]),
        if (tempStr.isNotEmpty || condition.isNotEmpty)
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              AppIcon(
                _weatherIcon(condition),
                size: 28,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 10,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        if (tempStr.isNotEmpty)
                          Text(
                            tempStr,
                            style: Theme.of(context)
                                .textTheme
                                .headlineMedium
                                ?.copyWith(fontWeight: FontWeight.w700),
                          ),
                        if (condition.isNotEmpty)
                          Text(
                            condition,
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                      ],
                    ),
                    if (feelsStr.isNotEmpty ||
                        humidity.isNotEmpty ||
                        wind.isNotEmpty ||
                        aqi.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Wrap(
                          spacing: 10,
                          runSpacing: 2,
                          children: [
                            if (feelsStr.isNotEmpty)
                              _mutedLabel(context,
                                  '${mozeT(context, 'Feels like', '体感')} $feelsStr'),
                            if (humidity.isNotEmpty)
                              _mutedLabel(context,
                                  '${mozeT(context, 'Humidity', '湿度')} $humidity'),
                            if (wind.isNotEmpty)
                              _mutedLabel(context,
                                  '${mozeT(context, 'Wind', '风力')} $wind'),
                            if (aqi.isNotEmpty)
                              _mutedLabel(context, 'AQI $aqi'),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        if (hours.isNotEmpty) ...[
          const SizedBox(height: 12),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (var i = 0; i < hours.length; i++)
                  Container(
                    margin: EdgeInsets.only(right: i == hours.length - 1 ? 0 : 8),
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerHighest.withValues(alpha: 0.45),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          iuiString(hours[i]['time']).ifEmpty(() => '—'),
                          style: Theme.of(context)
                              .textTheme
                              .labelSmall
                              ?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                        const SizedBox(height: 4),
                        AppIcon(
                          _weatherIcon(iuiString(hours[i]['condition'])
                              .ifEmpty(() => condition)),
                          size: 16,
                          color: scheme.onSurfaceVariant,
                        ),
                        const SizedBox(height: 4),
                        Text(
                          _formatTemp(hours[i]['temp'], unit).ifEmpty(() => '—'),
                          style: Theme.of(context)
                              .textTheme
                              .labelMedium
                              ?.copyWith(fontWeight: FontWeight.w600),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ],
        if (visibleDays.isNotEmpty) ...[
          const SizedBox(height: 10),
          for (var i = 0; i < visibleDays.length; i++) ...[
            if (i > 0)
              Divider(
                  height: 10,
                  color: scheme.outlineVariant.withValues(alpha: 0.28)),
            _weatherDayRow(context, visibleDays[i], unit, minAll, maxAll),
          ],
          if (days.length > 5)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: () => setState(() => _expandedAll = !_expandedAll),
                child: Text(_expandedAll
                    ? mozeT(context, 'Show fewer days', '收起更多天预报')
                    : mozeT(context, 'Show all ${days.length} days',
                        '展开全部 ${days.length} 天')),
              ),
            ),
        ],
        if (note.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              note,
              style: Theme.of(context)
                  .textTheme
                  .bodySmall
                  ?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ),
      ],
    );
  }

  Widget _weatherDayRow(BuildContext context, Map<String, Object?> day,
      String unit, double minAll, double maxAll) {
    final scheme = Theme.of(context).colorScheme;
    final label = iuiString(day['day']).ifEmpty(() => '—');
    final cond = iuiString(day['condition']);
    final loNum = iuiAsFiniteDouble(day['lo']);
    final hiNum = iuiAsFiniteDouble(day['hi']);
    final loStr = _formatTemp(day['lo'], unit);
    final hiStr = _formatTemp(day['hi'], unit);

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Expanded(
            flex: 3,
            child: Text(label, style: Theme.of(context).textTheme.bodyMedium),
          ),
          if (cond.isNotEmpty) ...[
            AppIcon(_weatherIcon(cond), size: 15, color: scheme.onSurfaceVariant),
            const SizedBox(width: 4),
            Expanded(
              flex: 3,
              child: Text(
                cond,
                style: Theme.of(context)
                    .textTheme
                    .bodySmall
                    ?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ),
          ],
          if (loNum != null && hiNum != null && maxAll > minAll)
            Expanded(
              flex: 4,
              child: Row(
                children: [
                  Text(
                    loStr,
                    style: Theme.of(context)
                        .textTheme
                        .labelMedium
                        ?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: LayoutBuilder(
                      builder: (context, c) {
                        final span = math.max(1e-6, maxAll - minAll);
                        final left =
                            ((loNum - minAll) / span).clamp(0.0, 1.0);
                        final right =
                            ((hiNum - minAll) / span).clamp(left, 1.0);
                        return Container(
                          height: 5,
                          decoration: BoxDecoration(
                            color: scheme.surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(99),
                          ),
                          child: Stack(
                            children: [
                              Positioned(
                                left: c.maxWidth * left,
                                width: math.max(4.0, c.maxWidth * (right - left)),
                                top: 0,
                                bottom: 0,
                                child: Container(
                                  decoration: BoxDecoration(
                                    gradient: LinearGradient(
                                      colors: [
                                        IuiTokens.temperatureColor(
                                          loNum,
                                          dark: IuiTokens.isDark(context),
                                        ),
                                        IuiTokens.temperatureColor(
                                          hiNum,
                                          dark: IuiTokens.isDark(context),
                                        ),
                                      ],
                                    ),
                                    borderRadius: BorderRadius.circular(99),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    hiStr,
                    style: Theme.of(context)
                        .textTheme
                        .labelMedium
                        ?.copyWith(fontWeight: FontWeight.w600),
                  ),
                ],
              ),
            )
          else if (loStr.isNotEmpty || hiStr.isNotEmpty)
            Text(
              [loStr, hiStr].where((s) => s.isNotEmpty).join(' – '),
              style: Theme.of(context)
                  .textTheme
                  .labelMedium
                  ?.copyWith(fontWeight: FontWeight.w600),
            ),
        ],
      ),
    );
  }

  String _formatTemp(Object? raw, String unit) {
    if (raw == null) return '';
    final u = unit.replaceAll(RegExp(r'^°\s+'), '°').trim();
    if (raw is num) {
      if (!raw.isFinite) return '';
      final n = IuiFormat.number(raw.toDouble(), grouping: false);
      if (u.isEmpty) return '$n°';
      return u.startsWith('°') ? '$n$u' : '$n$u';
    }
    final s = '$raw'.replaceAll(RegExp(r'°\s+([CFK])'), r'°$1').trim();
    if (s.isEmpty) return '';
    if (u.isNotEmpty &&
        !s.contains('°') &&
        !s.toLowerCase().contains(u.toLowerCase())) {
      return u.startsWith('°') ? '$s$u' : '$s $u';
    }
    return s;
  }

  IconData _weatherIcon(String condition) {
    final c = condition.toLowerCase();
    if (c.contains('rain') || c.contains('drizzle') || c.contains('雨')) {
      return Icons.water_drop_outlined;
    }
    if (c.contains('snow') || c.contains('sleet') || c.contains('雪')) {
      return Icons.ac_unit;
    }
    if (c.contains('thunder') || c.contains('storm') || c.contains('雷')) {
      return Icons.thunderstorm_outlined;
    }
    if (c.contains('fog') || c.contains('mist') || c.contains('霾') || c.contains('雾')) {
      return Icons.blur_on;
    }
    if (c.contains('wind') || c.contains('风')) {
      return Icons.air;
    }
    if (c.contains('cloud') || c.contains('overcast') || c.contains('阴') || c.contains('多云')) {
      return Icons.cloud_outlined;
    }
    if (c.contains('sun') || c.contains('clear') || c.contains('晴')) {
      return Icons.wb_sunny_outlined;
    }
    return Icons.thermostat_outlined;
  }

  // ----------------------------------------------------------------- Finance
  Widget _buildFinance(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final r = widget.root;
    final currency = iuiString(r['currency']);
    final totalLabel = iuiString(r['totalLabel'])
        .ifEmpty(() => mozeT(context, 'Total', '合计'));
    final totalStr = _moneyString(r['total'], currency);
    final changeStr = iuiString(r['change']);
    final tone = iuiString(r['tone']).toLowerCase();
    final items = iuiMapList(r['items'], stringKey: 'label');
    final note = iuiString(r['note']);

    if (totalStr.isEmpty && changeStr.isEmpty && items.isEmpty) {
      return _weakFallback(context);
    }

    final changeColor = _deltaColor(context, changeStr, tone);
    final visibleItems =
        _expandedAll || items.length <= 5 ? items : items.take(5).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _provenanceBar(context, extra: [iuiString(r['period'])]),
        if (totalStr.isNotEmpty || changeStr.isNotEmpty)
          Wrap(
            spacing: 10,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    totalLabel,
                    style: Theme.of(context)
                        .textTheme
                        .labelSmall
                        ?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                  if (totalStr.isNotEmpty)
                    Text(
                      totalStr,
                      style: Theme.of(context)
                          .textTheme
                          .headlineSmall
                          ?.copyWith(fontWeight: FontWeight.w700),
                    ),
                ],
              ),
              if (changeStr.isNotEmpty)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                  decoration: BoxDecoration(
                    color: changeColor.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    changeStr,
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                          color: changeColor,
                          fontWeight: FontWeight.w700,
                        ),
                  ),
                ),
            ],
          ),
        if (visibleItems.isNotEmpty) ...[
          const SizedBox(height: 10),
          for (var i = 0; i < visibleItems.length; i++) ...[
            if (i > 0)
              Divider(
                  height: 10,
                  color: scheme.outlineVariant.withValues(alpha: 0.28)),
            _financeRow(context, visibleItems[i], currency),
          ],
          if (items.length > 5)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: () => setState(() => _expandedAll = !_expandedAll),
                child: Text(_expandedAll
                    ? mozeT(context, 'Show fewer items', '收起更多明细')
                    : mozeT(context, 'Show all ${items.length} items',
                        '展开全部 ${items.length} 项')),
              ),
            ),
        ],
        if (note.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              note,
              style: Theme.of(context)
                  .textTheme
                  .bodySmall
                  ?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ),
      ],
    );
  }

  Widget _financeRow(
      BuildContext context, Map<String, Object?> item, String currency) {
    final scheme = Theme.of(context).colorScheme;
    final label = iuiString(item['label']).ifEmpty(() => '—');
    final sub = iuiString(item['sub'])
        .ifEmpty(() => iuiString(item['category']))
        .ifEmpty(() => iuiString(item['time']));
    final val = _moneyString(item['value'], currency).ifEmpty(() => '—');
    final change = iuiString(item['change']);
    final changeColor = _deltaColor(context, change, iuiString(item['tone']));

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: Theme.of(context)
                      .textTheme
                      .bodyMedium
                      ?.copyWith(fontWeight: FontWeight.w500),
                ),
                if (sub.isNotEmpty)
                  Text(
                    sub,
                    style: Theme.of(context)
                        .textTheme
                        .bodySmall
                        ?.copyWith(color: scheme.onSurfaceVariant),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                val,
                style: Theme.of(context)
                    .textTheme
                    .bodyMedium
                    ?.copyWith(fontWeight: FontWeight.w700),
              ),
              if (change.isNotEmpty)
                Text(
                  change,
                  style: Theme.of(context)
                      .textTheme
                      .labelSmall
                      ?.copyWith(color: changeColor, fontWeight: FontWeight.w600),
                ),
            ],
          ),
        ],
      ),
    );
  }

  String _moneyString(Object? raw, String currency) {
    if (raw == null) return '';
    if (raw is num) {
      if (!raw.isFinite) return '';
      return IuiFormat.money(raw.toDouble(), currency);
    }
    final s = '$raw'.trim();
    if (s.isEmpty) return '';
    if (currency.isNotEmpty &&
        !s.contains(currency) &&
        !s.contains('¥') &&
        !s.contains('\$') &&
        !s.contains('€')) {
      return currency.length == 1 && !RegExp(r'[A-Za-z]').hasMatch(currency)
          ? '$currency$s'
          : '$s $currency';
    }
    return s;
  }

  Color _deltaColor(BuildContext context, String change, String tone) {
    final scheme = Theme.of(context).colorScheme;
    if (tone == 'up' || tone == 'gain') return scheme.success;
    if (tone == 'down' || tone == 'loss') return scheme.error;
    if (change.startsWith('+')) return scheme.success;
    if (change.startsWith('-')) return scheme.error;
    return scheme.onSurfaceVariant;
  }

  // ------------------------------------------------------------------ Sports
  Widget _buildSports(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final r = widget.root;
    final matches = iuiMapList(r['matches'], stringKey: 'home');
    if (matches.isEmpty) return _weakFallback(context);

    final visible =
        _expandedAll || matches.length <= 4 ? matches : matches.take(4).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _provenanceBar(context, extra: [iuiString(r['league'])]),
        for (var i = 0; i < visible.length; i++) ...[
          if (i > 0)
            Divider(
                height: 14,
                color: scheme.outlineVariant.withValues(alpha: 0.28)),
          _sportsMatchRow(context, visible[i], i),
        ],
        if (matches.length > 4)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: () => setState(() => _expandedAll = !_expandedAll),
              child: Text(_expandedAll
                  ? mozeT(context, 'Show fewer matches', '收起更多场次')
                  : mozeT(context, 'Show all ${matches.length} matches',
                      '展开全部 ${matches.length} 场')),
            ),
          ),
      ],
    );
  }

  Widget _sportsMatchRow(
      BuildContext context, Map<String, Object?> m, int index) {
    final scheme = Theme.of(context).colorScheme;
    final home = iuiString(m['home']).ifEmpty(() => '—');
    final away = iuiString(m['away']).ifEmpty(() => '—');
    final homeScore = _scoreText(m['homeScore']);
    final awayScore = _scoreText(m['awayScore']);
    final status = iuiString(m['status']);
    final time = iuiString(m['time']);
    final venue = iuiString(m['venue']).ifEmpty(() => iuiString(m['league']));
    final note = iuiString(m['note']).ifEmpty(() => iuiString(m['detail']));
    final isLive = status.toLowerCase().contains('live') ||
        status.contains('进行');
    final isExpanded = _expandedRows.contains(index);

    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: note.isEmpty && venue.isEmpty
          ? null
          : () => setState(() {
                if (!_expandedRows.remove(index)) _expandedRows.add(index);
              }),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (status.isNotEmpty)
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                    decoration: BoxDecoration(
                      color: (isLive ? scheme.success : scheme.surfaceContainerHighest)
                          .withValues(alpha: isLive ? 0.16 : 0.7),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      status,
                      style: Theme.of(context).textTheme.labelSmall?.copyWith(
                            color: isLive
                                ? scheme.success
                                : scheme.onSurfaceVariant,
                            fontWeight: FontWeight.w700,
                          ),
                    ),
                  ),
                if (time.isNotEmpty)
                  Text(
                    time,
                    style: Theme.of(context)
                        .textTheme
                        .labelSmall
                        ?.copyWith(color: scheme.onSurfaceVariant),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            _teamScoreLine(context, home, homeScore),
            const SizedBox(height: 3),
            _teamScoreLine(context, away, awayScore),
            if (isExpanded && (venue.isNotEmpty || note.isNotEmpty))
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  [venue, note].where((s) => s.isNotEmpty).join(' · '),
                  style: Theme.of(context)
                      .textTheme
                      .bodySmall
                      ?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _teamScoreLine(BuildContext context, String team, String score) {
    return Row(
      children: [
        Expanded(
          child: Text(
            team,
            style: Theme.of(context)
                .textTheme
                .bodyMedium
                ?.copyWith(fontWeight: FontWeight.w600),
          ),
        ),
        const SizedBox(width: 12),
        Text(
          score.isEmpty ? '—' : score,
          style: Theme.of(context)
              .textTheme
              .titleMedium
              ?.copyWith(fontWeight: FontWeight.w700),
        ),
      ],
    );
  }

  String _scoreText(Object? raw) {
    if (raw == null) return '';
    if (raw is num) return raw.isFinite ? '${raw.round()}' : '';
    return '$raw'.trim();
  }

  // ---------------------------------------------------------------- Shopping
  Widget _buildShopping(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final r = widget.root;
    final currency = iuiString(r['currency']);
    final products = iuiMapList(r['products'], stringKey: 'name');
    if (products.isEmpty) return _weakFallback(context);

    final visible = _expandedAll || products.length <= 4
        ? products
        : products.take(4).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _provenanceBar(context, extra: [iuiString(r['query'])]),
        for (var i = 0; i < visible.length; i++) ...[
          if (i > 0)
            Divider(
                height: 14,
                color: scheme.outlineVariant.withValues(alpha: 0.28)),
          _productRow(context, visible[i], currency, i),
        ],
        if (products.length > 4)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: () => setState(() => _expandedAll = !_expandedAll),
              child: Text(_expandedAll
                  ? mozeT(context, 'Show fewer products', '收起更多商品')
                  : mozeT(context, 'Show all ${products.length} products',
                      '展开全部 ${products.length} 件')),
            ),
          ),
      ],
    );
  }

  Widget _productRow(BuildContext context, Map<String, Object?> p,
      String currency, int index) {
    final scheme = Theme.of(context).colorScheme;
    final name = iuiString(p['name']).ifEmpty(() => '—');
    final price = _moneyString(p['price'], currency);
    final origPrice = _moneyString(p['originalPrice'], currency);
    final rating = iuiString(p['rating']);
    final merchant = iuiString(p['merchant']).ifEmpty(() => iuiString(p['tag']));
    final note = iuiString(p['note']).ifEmpty(() => iuiString(p['specs']));
    final cta = iuiString(p['cta']);
    final ctaPrompt = iuiString(p['ctaPrompt']);
    final isExpanded = _expandedRows.contains(index);

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: note.isEmpty
                ? null
                : () => setState(() {
                      if (!_expandedRows.remove(index)) _expandedRows.add(index);
                    }),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  style: Theme.of(context)
                      .textTheme
                      .titleSmall
                      ?.copyWith(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (price.isNotEmpty)
                      Text(
                        price,
                        style: Theme.of(context).textTheme.titleMedium?.copyWith(
                              color: scheme.primary,
                              fontWeight: FontWeight.w700,
                            ),
                      ),
                    if (origPrice.isNotEmpty)
                      Text(
                        origPrice,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                              decoration: TextDecoration.lineThrough,
                            ),
                      ),
                    if (rating.isNotEmpty)
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          AppIcon(Icons.star_rounded,
                              size: 15, color: scheme.warning),
                          const SizedBox(width: 2),
                          Text(rating,
                              style: Theme.of(context).textTheme.labelMedium),
                        ],
                      ),
                    if (merchant.isNotEmpty) _mutedLabel(context, merchant),
                    if (note.isNotEmpty)
                      Text(
                        isExpanded
                            ? mozeT(context, 'Hide details', '收起详情')
                            : mozeT(context, 'Details', '详情'),
                        style: Theme.of(context).textTheme.labelSmall?.copyWith(
                              color: scheme.primary,
                            ),
                      ),
                  ],
                ),
                if (isExpanded && note.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      note,
                      style: Theme.of(context)
                          .textTheme
                          .bodySmall
                          ?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ),
              ],
            ),
          ),
          if (!widget.previewOnly && ctaPrompt.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: FilledButton.tonal(
                onPressed: () => widget.onPrompt(ctaPrompt),
                child: Text(cta.isNotEmpty
                    ? cta
                    : mozeT(context, 'Ask about item', '进一步询问')),
              ),
            ),
        ],
      ),
    );
  }

  // -------------------------------------------------------------- Restaurant
  Widget _buildRestaurant(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final r = widget.root;
    final restaurants = iuiMapList(r['restaurants'], stringKey: 'name');
    if (restaurants.isEmpty) return _weakFallback(context);

    final visible = _expandedAll || restaurants.length <= 4
        ? restaurants
        : restaurants.take(4).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _provenanceBar(context, extra: [iuiString(r['area'])]),
        for (var i = 0; i < visible.length; i++) ...[
          if (i > 0)
            Divider(
                height: 14,
                color: scheme.outlineVariant.withValues(alpha: 0.28)),
          _restaurantRow(context, visible[i], i),
        ],
        if (restaurants.length > 4)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: () => setState(() => _expandedAll = !_expandedAll),
              child: Text(_expandedAll
                  ? mozeT(context, 'Show fewer places', '收起更多餐厅')
                  : mozeT(context, 'Show all ${restaurants.length} places',
                      '展开全部 ${restaurants.length} 家')),
            ),
          ),
      ],
    );
  }

  Widget _restaurantRow(
      BuildContext context, Map<String, Object?> place, int index) {
    final scheme = Theme.of(context).colorScheme;
    final name = iuiString(place['name']).ifEmpty(() => '—');
    final cuisine = iuiString(place['cuisine']);
    final price = iuiString(place['price']);
    final rating = iuiString(place['rating']);
    final distance = iuiString(place['distance']);
    final address = iuiString(place['address']);
    final note = iuiString(place['note']);
    final slots = (place['slots'] is List)
        ? (place['slots'] as List)
            .map((e) => '$e'.trim())
            .where((s) => s.isNotEmpty)
            .toList()
        : const <String>[];
    final chosenSlot = _selectedSlots[index];
    final isExpanded = _expandedRows.contains(index);

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: address.isEmpty && note.isEmpty
                ? null
                : () => setState(() {
                      if (!_expandedRows.remove(index)) _expandedRows.add(index);
                    }),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  style: Theme.of(context)
                      .textTheme
                      .titleSmall
                      ?.copyWith(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 3),
                Wrap(
                  spacing: 8,
                  runSpacing: 2,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (cuisine.isNotEmpty) _mutedLabel(context, cuisine),
                    if (price.isNotEmpty) _mutedLabel(context, price),
                    if (rating.isNotEmpty)
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          AppIcon(Icons.star_rounded,
                              size: 14, color: scheme.warning),
                          const SizedBox(width: 2),
                          Text(rating,
                              style: Theme.of(context).textTheme.labelMedium),
                        ],
                      ),
                    if (distance.isNotEmpty) _mutedLabel(context, distance),
                  ],
                ),
                if (isExpanded && (address.isNotEmpty || note.isNotEmpty))
                  Padding(
                    padding: const EdgeInsets.only(top: 5),
                    child: Text(
                      [address, note].where((s) => s.isNotEmpty).join(' · '),
                      style: Theme.of(context)
                          .textTheme
                          .bodySmall
                          ?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ),
              ],
            ),
          ),
          if (slots.isNotEmpty) ...[
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                for (final slot in slots)
                  IuiChoice(
                    label: Text(slot),
                    selected: chosenSlot == slot,
                    onSelected: widget.previewOnly
                        ? null
                        : (sel) => setState(() {
                              if (sel) {
                                _selectedSlots[index] = slot;
                              } else {
                                _selectedSlots.remove(index);
                              }
                            }),
                  ),
              ],
            ),
            if (!widget.previewOnly && chosenSlot != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      mozeT(
                        context,
                        'Draft suggestion only — does not book automatically.',
                        '仅生成预约草稿，不会自动预订。',
                      ),
                      style: Theme.of(context)
                          .textTheme
                          .labelSmall
                          ?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                    TextButton(
                      onPressed: () => widget.onPrompt(
                        mozeT(
                          context,
                          'Prepare reservation details for $name at $chosenSlot.',
                          '帮我按 $name $chosenSlot 准备预订确认信息。',
                        ),
                      ),
                      child: Text(mozeT(context, 'Use slot', '按此时段继续')),
                    ),
                  ],
                ),
              ),
          ],
        ],
      ),
    );
  }

  Widget _mutedLabel(BuildContext context, String text) => Text(
        text,
        style: Theme.of(context)
            .textTheme
            .bodySmall
            ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
      );
}

extension _StringEmptyFallback on String {
  String ifEmpty(String Function() next) => isEmpty ? next() : this;
}
