// Replacement regression based on the historical test topic, not recovered source.
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/widgets/moze_product_components.dart';

void main() {
  testWidgets('Header action survives narrow layout', (t) async {
    var tapped = false;
    await t.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SizedBox(
                width: 280,
                child: MozeSectionHeader('Tasks',
                    trailing: IconButton(
                        icon: const Icon(Icons.add),
                        onPressed: () => tapped = true))))));
    await t.tap(find.byIcon(Icons.add));
    expect(tapped, isTrue);
  });
}
