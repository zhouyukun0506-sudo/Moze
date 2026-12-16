// Replacement regression based on the historical test topic, not recovered source.
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/widgets/chat_markdown.dart';

void main() {
  testWidgets('Long mixed script message wraps in a narrow pane', (t) async {
    await t.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SingleChildScrollView(
                child: SizedBox(
                    width: 220,
                    child: ChatMarkdown(
                        data: '中文🙂 abc ' * 300,
                        allowExternalResources: false))))));
    await t.pump();
    expect(t.takeException(), isNull);
    expect(t.getSize(find.byType(ChatMarkdown)).height, greaterThan(220));
  });
}
