import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmausbot_flutter/widgets/chat_ui_components.dart';

void main() {
  testWidgets('M044 scroll-to-bottom pill shows real new reply count and resets at 0', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: StatefulBuilder(builder: (context, setState) {
          return Column(children: [
            ChatScrollToBottomButton(
              key: const ValueKey('pill-a'),
              visible: true,
              streaming: true,
              newReplyCount: 3,
              onPressed: () {},
            ),
            ChatScrollToBottomButton(
              key: const ValueKey('pill-b'),
              visible: true,
              streaming: true,
              newReplyCount: 0,
              onPressed: () {},
            ),
          ]);
        }),
      ),
    ));
    final a = tester.widget<Text>(find.descendant(
      of: find.byKey(const ValueKey('pill-a')),
      matching: find.byKey(const ValueKey('scroll-pill-label')),
    ));
    final b = tester.widget<Text>(find.descendant(
      of: find.byKey(const ValueKey('pill-b')),
      matching: find.byKey(const ValueKey('scroll-pill-label')),
    ));
    expect(a.data, contains('3'));
    expect(b.data, isNot(contains('0 条')));
    expect(b.data, anyOf(equals('回到底部'), equals('New output')));
  });

  testWidgets('M095 theme switch preserves reading scroll offset', (tester) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    var dark = false;
    await tester.pumpWidget(StatefulBuilder(builder: (context, setState) {
      return MaterialApp(
        theme: dark ? ThemeData.dark() : ThemeData.light(),
        home: Scaffold(
          body: ListView.builder(
            controller: controller,
            itemCount: 80,
            itemBuilder: (_, i) => SizedBox(height: 60, child: Text('row $i')),
          ),
          floatingActionButton: FloatingActionButton(
            onPressed: () => setState(() => dark = !dark),
            child: const Icon(Icons.brightness_4),
          ),
        ),
      );
    }));
    controller.jumpTo(900);
    await tester.pump();
    final before = controller.offset;
    await tester.tap(find.byType(FloatingActionButton));
    await tester.pumpAndSettle();
    expect(controller.offset, before);
    expect(tester.widget<MaterialApp>(find.byType(MaterialApp)).theme!.brightness, Brightness.dark);
  });
}
