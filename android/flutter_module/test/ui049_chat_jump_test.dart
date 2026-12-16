// Replacement regression based on the historical test topic, not recovered source.
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/widgets/chat_ui_components.dart';

void main() {
  testWidgets('Jump to latest while streaming', (t) async {
    var jumps = 0;
    await t.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Center(
                child: ChatScrollToBottomButton(
                    visible: true,
                    streaming: true,
                    onPressed: () => jumps++)))));
    await t.pumpAndSettle();
    await t.tap(find.byType(ChatScrollToBottomButton));
    await t.pump();
    expect(jumps, 1);
  });
}
