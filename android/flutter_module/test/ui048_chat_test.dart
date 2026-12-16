// Replacement regression based on the historical test topic, not recovered source.
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/widgets/chat_ui_components.dart';

void main() {
  testWidgets('Prompt text remains distinct from its display label', (t) async {
    var selected = '';
    await t.pumpWidget(MaterialApp(
        home: Scaffold(
            body: ChatEmptyWelcome(
                title: 'Start',
                prompts: const [(label: 'Plan', prompt: 'Detailed plan')],
                onSelectPrompt: (s) => selected = s))));
    await t.tap(find.text('Plan'));
    expect(selected, 'Detailed plan');
  });
}
