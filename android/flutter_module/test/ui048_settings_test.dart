// Replacement regression based on the historical test topic, not recovered source.
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/widgets/moze_settings_layout.dart';

void main() {
  testWidgets('Settings list retains field through resize', (t) async {
    Widget settings(double w) => MaterialApp(
        home: Scaffold(
            body: SizedBox(
                width: w,
                child: const SettingsPaneList(children: [TextField()]))));
    await t.pumpWidget(settings(660));
    await t.enterText(find.byType(TextField), 'kept');
    await t.pumpWidget(settings(310));
    expect(find.text('kept'), findsOneWidget);
  });
}
