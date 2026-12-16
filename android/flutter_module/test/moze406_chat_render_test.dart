import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/main.dart';

import 'moze_chat_detail_flow_test.dart' show Fixture, message;

void main() {
  testWidgets('crossing the follow threshold only rebuilds the floating button',
      (t) async {
    final h =
        Fixture('read406', List.generate(5000, (i) => message(i, 'Text $i')));
    await h.open(t);
    final list = find.byKey(const ValueKey('transcript:read406'));
    final controller = t.widget<ListView>(list).controller!;
    final field = find.byType(TextField).last;
    await t.enterText(field, '下一条消息');
    await t.pumpAndSettle();
    final before = t.widget<TextField>(field);
    final lastVisible = find
        .byWidgetPredicate((w) => w is ChatMarkdown && w.data == 'Text 4999');
    final row = t.widget(lastVisible);
    for (final delta in [48.0, 0.0, 42.0, 0.0]) {
      controller.jumpTo(delta);
      await t.pump();
      await t.pump(const Duration(milliseconds: 250));
      final pill = t.widget<ChatScrollToBottomButton>(
          find.byType(ChatScrollToBottomButton));
      expect(pill.visible, delta > 24);
      expect(t.widget<TextField>(field).controller!.text, '下一条消息');
      expect(identical(before, t.widget<TextField>(field)), isTrue,
          reason: 'The draft input is independent of the scroll position.');
      expect(identical(row, t.widget(lastVisible)), isTrue,
          reason: 'The same visible message must not be rebuilt on threshold.');
    }
    await h.close(t);
  });

  testWidgets(
      'a short completed code block survives streamed prose but '
      'respects changes, wrap, width and theme', (t) async {
    Future<void> render(String line, String tail,
        {double width = 350, bool dark = false, String lang = 'dart'}) async {
      await t.pumpWidget(MaterialApp(
        theme: dark ? ThemeData.dark() : ThemeData.light(),
        home: Scaffold(
          body: SizedBox(
            width: width,
            child: SingleChildScrollView(
              child: ChatMarkdown(
                  data: '```$lang\n$line\n```\n\n$tail', streaming: true),
            ),
          ),
        ),
      ));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
    }

    const line = 'print(406);';
    await render(line, 'Done');
    final first = t.widget<Text>(find.text(line));
    expect(first.softWrap, isTrue);
    await render(line, 'Done two');
    expect(find.text('Done two'), findsOneWidget);
    expect(identical(first, t.widget<Text>(find.text(line))), isTrue);
    await render(line, 'Done three', width: 700);
    expect(t.widget<Text>(find.text(line)).softWrap, isFalse);
    await t.tap(find.byTooltip('Wrap code'));
    await t.pumpAndSettle();
    expect(t.widget<Text>(find.text(line)).softWrap, isTrue);
    await render(line, 'New theme', width: 700, dark: true);
    expect(t.widget<Text>(find.text(line)).style!.color,
        isNot(first.style!.color));
    await render('printf("new");', 'Changed',
        width: 700, dark: true, lang: 'c');
    expect(find.text(line), findsNothing);
    expect(find.text('printf("new");'), findsOneWidget);
    expect(find.text('c'), findsOneWidget);
  });
  testWidgets('a changed fence cannot show the previous clipboard receipt',
      (t) async {
    String? copied;
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String;
      }
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    Future<void> render(String code) => t.pumpWidget(MaterialApp(
        home: Scaffold(body: ChatMarkdown(data: '```dart\n$code\n```'))));
    await render('x = 1;');
    await t.tap(find.text('Copy'));
    await t.pump();
    expect(copied, 'x = 1;');
    expect(find.text('Copied'), findsOneWidget);
    await render('x = 2;');
    await t.pump();
    expect(find.text('x = 2;'), findsOneWidget);
    expect(find.text('Copied'), findsNothing);
    await t.tap(find.text('Copy'));
    await t.pump();
    expect(copied, 'x = 2;');
    await t.pump(const Duration(milliseconds: 1800));
    expect(find.text('Copied'), findsNothing);
  });
}
