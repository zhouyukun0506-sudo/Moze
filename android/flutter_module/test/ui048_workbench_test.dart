// Replacement regression based on the historical test topic, not recovered source.
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/main.dart';

void main() {
  testWidgets(
      'Inactive workbench survives opening and closing without a request',
      (t) async {
    await t.pumpWidget(MaterialApp(
        home: Scaffold(
            body: WorkbenchPage(
                active: false,
                onChat: (a, b) async {},
                onRoute: (a) async {},
                onTemplate: (a) async {}))));
    expect(find.byType(WorkbenchPage), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
  });
}
