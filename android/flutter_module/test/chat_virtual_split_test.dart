import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/chat_virtual_split.dart';

void main() {
  testWidgets('windows focus, resize, swap and collapse without losing a draft',
      (tester) async {
    var open = false;
    var toolFocused = true;
    late StateSetter updateHost;
    const chatField = ValueKey('chat-field');
    const browserBody = ValueKey('browser-body');
    const chatWindow = ValueKey('virtual-chat-window');
    const toolWindow = ValueKey('virtual-tool-window');
    const divider = ValueKey('virtual-screen-divider');

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 400,
            height: 500,
            child: StatefulBuilder(builder: (context, setState) {
              updateHost = setState;
              return ChatVirtualSplit(
                chat: const TextField(key: chatField),
                tool: const SizedBox.expand(
                  key: browserBody,
                  child: Center(child: Text('Browser content')),
                ),
                open: open,
                toolFocused: toolFocused,
                toolIcon: Icons.language,
                toolLabel: 'browser',
                onFocus: (focused) => setState(() => toolFocused = focused),
                onClose: () => setState(() => open = false),
              );
            }),
          ),
        ),
      ),
    ));
    await tester.enterText(find.byKey(chatField), 'Unsent draft');
    await tester.pumpAndSettle();

    expect(find.text('Browser content'), findsNothing);
    updateHost(() => open = true);
    await tester.pumpAndSettle();

    final chat = find.byKey(chatWindow);
    final tool = find.byKey(toolWindow);
    expect(tester.getSize(chat).width, lessThan(80));
    expect(tester.getSize(tool).width, greaterThan(300));
    final chatContent = find.byKey(chatField);
    final browserContent = find.byKey(browserBody);
    final focusedWidth = tester.getSize(tool).width;
    expect(tester.getRect(chatContent).width, closeTo(focusedWidth, .01));
    expect(tester.getRect(browserContent).width, closeTo(focusedWidth, .01));
    await tester.tap(find.bySemanticsLabel('Focus chat'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 90));
    expect(tester.getSize(tool).width, lessThan(focusedWidth));
    expect(tester.getRect(chatContent).width, closeTo(focusedWidth, .01));
    expect(tester.getRect(browserContent).width, closeTo(focusedWidth, .01));
    await tester.pumpAndSettle();
    expect(tester.getSize(chat).width, greaterThan(300));
    expect(find.text('Unsent draft'), findsOneWidget);

    await tester.timedDrag(find.byKey(divider), const Offset(-131, 0),
        const Duration(milliseconds: 650));
    await tester.pumpAndSettle();
    expect(tester.getSize(chat).width, closeTo(tester.getSize(tool).width, 1));
    expect(tester.getRect(chatContent).width,
        closeTo(tester.getSize(chat).width, 1));
    expect(tester.getRect(browserContent).width,
        closeTo(tester.getSize(tool).width, 1));

    await tester.tap(find.byTooltip('Arrange windows'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Swap sides'));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(tool).dx, lessThan(tester.getTopLeft(chat).dx));

    await tester.tap(find.byTooltip('Arrange windows'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Close split view'));
    await tester.pumpAndSettle();
    expect(tester.getSize(chat).width, 400);
    expect(find.text('Unsent draft'), findsOneWidget);
    expect(find.text('Browser content'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
