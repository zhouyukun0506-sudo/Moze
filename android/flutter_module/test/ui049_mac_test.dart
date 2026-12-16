// Replacement regression based on the historical test topic, not recovered source.
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/widgets/moze_desktop_chat_split.dart';

void main() {
  testWidgets('Narrow window preserves desktop editor state', (t) async {
    Widget panel(bool open) => MaterialApp(
        home: Scaffold(
            body: MozeDesktopChatSplit(
                expanded: open,
                sidebar: const Text('sidebar'),
                content: const TextField())));
    await t.pumpWidget(panel(true));
    await t.pumpAndSettle();
    final state = t.state(find.byType(TextField));
    await t.binding.setSurfaceSize(const Size(360, 600));
    addTearDown(() => t.binding.setSurfaceSize(null));
    await t.pumpAndSettle();
    expect(t.state(find.byType(TextField)), same(state));
    expect(t.takeException(), isNull);
  });
}
