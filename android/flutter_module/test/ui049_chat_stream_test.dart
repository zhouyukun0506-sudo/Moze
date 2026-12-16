// Replacement regression based on the historical test topic, not recovered source.
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/widgets/chat_markdown.dart';

void main() {
  testWidgets('Final stream replaces partial message', (t) async {
    Widget frame(String text, bool active) => MaterialApp(
        home: Scaffold(body: ChatMarkdown(data: text, streaming: active)));
    await t.pumpWidget(frame('partial', true));
    await t.pumpWidget(frame('finished', false));
    await t.pumpAndSettle();
    expect(find.text('finished', findRichText: true), findsWidgets);
    expect(find.text('partial', findRichText: true), findsNothing);
  });
}
