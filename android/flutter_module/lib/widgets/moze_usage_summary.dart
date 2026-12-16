import 'package:material_ui/material_ui.dart';
import 'moze_product_components.dart';

class UsageReading {
  final Map<String, Object?> values;
  UsageReading.plan(Map<String, Object?> data)
      : values = Map.unmodifiable(data);
}

class MozeUsageSummary extends StatelessWidget {
  const MozeUsageSummary(
      {super.key, required this.title, required this.reading});
  final String title;
  final UsageReading reading;
  @override
  Widget build(BuildContext context) {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final data = reading.values;
    final missing = zh ? '暂无' : 'Unavailable';
    String money(Object? n) => n is num && n.isFinite && n >= 0
        ? '\$' + n.toStringAsFixed(2)
        : missing;
    final partial = data['unpricedTurns'];
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(title, style: MozeStyle.title(context)),
      Wrap(spacing: 18, runSpacing: 8, children: [
        for (final entry in [
          ('Tokens', data['tokens']?.toString() ?? missing),
          (zh ? '轮次' : 'Turns', data['turns']?.toString() ?? missing),
          (zh ? '费用' : 'Cost', money(data['cost']))
        ])
          Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(entry.$1, style: MozeStyle.metadata(context)),
            Text(entry.$2)
          ])
      ]),
      if (partial is num && partial > 0)
        MozeFeedback(
            kind: MozeFeedbackKind.partial,
            compact: true,
            title: zh ? '部分轮次未计价' : 'Some turns are unpriced'),
      if (data['estimatedCost'] is num)
        Text((zh ? '估算费用 ' : 'Estimate ') + money(data['estimatedCost'])),
      if (data['billableCost'] is num)
        Text((zh ? '计费金额 ' : 'Billable ') + money(data['billableCost'])),
    ]);
  }
}
