import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmausbot_flutter/main.dart' show SuperBrainStatusCapsule;

void main() {
  testWidgets('mid-task review distinguishes delivery from advice only',
      (tester) async {
    for (final state in {
      'steered': 'Sent to running task',
      'refused': 'Advice only',
      'expired': 'No longer current',
      'indeterminate': 'Delivery unconfirmed',
    }.entries) {
      await tester.pumpWidget(MaterialApp(
        home: SuperBrainStatusCapsule(
          activity: {
            'phase': 'done',
            'checkpoint': 'tool_progress',
            'delivery': state.key,
          },
          onTap: () {},
        ),
      ));
      expect(find.text('Super Brain · Mid-task review'), findsOneWidget);
      expect(find.text('Tool results · ${state.value}'), findsOneWidget);
    }
  });
}
