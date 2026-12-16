// Replacement regression based on the historical test topic, not recovered source.
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/widgets/moze_usage_summary.dart';

void main() {
  testWidgets('Distinguish estimate, zero billed and missing price', (t) async {
    Widget view(Map<String, Object?> m) => MaterialApp(
        home: Scaffold(
            body: MozeUsageSummary(
                title: 'Usage', reading: UsageReading.plan(m))));
    await t.pumpWidget(
        view({'estimatedCost': 0.16, 'billableCost': 0, 'cost': null}));
    expect(find.text(r'Estimate $0.16'), findsOneWidget);
    expect(find.text(r'Billable $0.00'), findsOneWidget);
    await t.pumpWidget(view({}));
    expect(find.textContaining('Billable'), findsNothing);
    expect(find.textContaining('Estimate'), findsNothing);
  });
}
