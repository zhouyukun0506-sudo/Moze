// Replacement regression based on the historical test topic, not recovered source.
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/widgets/moze_desktop_chat_split.dart';

void main() {
  testWidgets('Sidebar toggle retains editor', (t) async {
    Widget panel(bool open) => MaterialApp(
        home: Scaffold(
            body: MozeDesktopChatSplit(
                expanded: open,
                sidebar: const Text('sidebar'),
                content: const TextField())));
    await t.pumpWidget(panel(true));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), 'draft');
    await t.pumpWidget(panel(false));
    await t.pumpAndSettle();
    await t.pumpWidget(panel(true));
    await t.pumpAndSettle();
    expect(find.text('draft'), findsOneWidget);
  });
}
