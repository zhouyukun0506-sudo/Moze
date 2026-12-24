import 'package:material_ui/material_ui.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_math_fork/flutter_math.dart' as fm;
import 'package:flutter_test/flutter_test.dart';
import 'package:openmausbot_flutter/widgets/chat_markdown.dart';

void main() {
  Future<void> render(WidgetTester t, String value,
      {bool live = true, bool dark = false, double scale = 1}) async {
    await t.pumpWidget(MaterialApp(
        theme: dark ? ThemeData.dark() : ThemeData.light(),
        home: Scaffold(
          body: MediaQuery(
            data: MediaQueryData(textScaler: TextScaler.linear(scale)),
            child: SingleChildScrollView(
              child: ChatMarkdown(data: value, streaming: live),
            ),
          ),
        )));
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
  }

  testWidgets('completed short stream group is reused as the next one grows',
      (t) async {
    final prefix = '${'**上海** 到小樽。' * 16}\n\n';
    await render(t, '${prefix}下一段');
    // Frozen groups render directly under one shared SelectionArea (no nested
    // ChatMarkdown wrapper), and their widget instances are cached and reused.
    final first = find.byWidgetPredicate(
        (w) => w is MarkdownBody && w.data == prefix.trimRight());
    expect(first, findsOneWidget);
    final group = t.widget(first);
    await render(t, '${prefix}下一段继续');
    expect(identical(t.widget(first), group), isTrue);
    expect(find.text('下一段继续'), findsOneWidget);
    await render(t, '切换到另一条回复。');
    expect(first, findsNothing);
    expect(find.text('切换到另一条回复。'), findsOneWidget);
  });

  testWidgets('math source has one local cache per visible occurrence',
      (t) async {
    const math = r'$x+1$';
    await render(t, '$math 和 $math，');
    final before = t.widgetList<fm.Math>(find.byType(fm.Math)).toList();
    expect(before.length, 2);
    expect(identical(before.first.ast, before.last.ast), isFalse);
    await render(t, '$math 和 $math，继续');
    final after = t.widgetList<fm.Math>(find.byType(fm.Math)).toList();
    expect(identical(before.first.ast, after.first.ast), isTrue);
    await render(t, r'$x+2$ 和 $x+1$，继续');
    expect(
        identical(
            after.first.ast, t.widget<fm.Math>(find.byType(fm.Math).first).ast),
        isFalse);
    await render(t, '$math 和 $math，继续', dark: true, scale: 2);
    expect(find.byType(fm.Math), findsNWidgets(2));
  });

  testWidgets('a late reference definition recombines the full document',
      (t) async {
    final intro = '${'正文内容。' * 30}\n\n';
    await render(t, '${intro}[网站][ref]');
    final text = '${intro}[网站][ref]\n\n[ref]: https://example.org';
    await render(t, text);
    expect(find.byWidgetPredicate((w) => w is MarkdownBody && w.data == text),
        findsOneWidget);
  });

  testWidgets('long rich answers preserve shared links, copy controls and math',
      (t) async {
    final answer = List.generate(
        18,
        (i) => '### $i\n\n${r"$x + 1$"}\n\n```dart\nprint($i);\n```\n\n'
            '|k|v|\n|---|---|\n|a|$i|').join('\n\n');
    await render(t, answer, live: false, scale: 2);
    expect(find.text('Copy'), findsNWidgets(18));
    expect(find.byType(fm.Math), findsNWidgets(18));
    expect(find.text('print(17);'), findsOneWidget);
    await render(t, answer, live: false, dark: true);
    expect(find.text('Copy'), findsNWidgets(18));
    expect(find.byType(fm.Math), findsNWidgets(18));
  });
}
