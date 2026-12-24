import 'package:material_ui/material_ui.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:openmausbot_flutter/widgets/chat_markdown.dart';

Widget _wrap(Widget child) => MaterialApp(
      locale: const Locale('zh'),
      supportedLocales: const [Locale('en'), Locale('zh')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: Scaffold(body: SizedBox(width: 600, child: child)),
    );

void main() {
  group('802 carry range resolver', () {
    test('同句两次按段落锚点回正确那次', () {
      const full = '开头第一句目标结论。补充说明。\n\n中间其他内容。\n\n第二段再次重复第一句目标结论。结尾。';
      final phrase = '第一句目标结论';
      final firstOcc = full.indexOf(phrase);
      final secondOcc = full.lastIndexOf(phrase);
      expect(firstOcc, isNonNegative);
      expect(secondOcc, greaterThan(firstOcc));

      final s1 = resolveCarryRangeStart(full, phrase,
          paragraphPlainText: '开头第一句目标结论。补充说明。', offsetInParagraph: 2);
      expect(s1, firstOcc);

      final s2 = resolveCarryRangeStart(full, phrase,
          paragraphPlainText: '第二段再次重复第一句目标结论。结尾。', offsetInParagraph: 6);
      expect(s2, secondOcc);

      expect(resolveCarryStartWithHint(full, phrase, secondOcc - 3), secondOcc);
    });

    test('跨段与含 Markdown 标记的选区也能用规范化锚点定位且不回退到无关位置', () {
      const full = '### 前置标题\n\n第一段 **加粗重点** 内容在这里。\n\n第二段 目标结尾词 收尾。';
      final start = resolveCarryRangeStart(
        full,
        '加粗重点 内容在这里。\n第二段 目标结尾词',
        paragraphPlainText: '第一段 加粗重点 内容在这里。',
        offsetInParagraph: 4,
      );
      expect(start, isNotNull);
      expect(full.indexOf('加粗重点', start! - 12), isNonNegative);
    });
  });

  testWidgets('onCarryAsk 按钮在 rebuild / 流式追加后仍可用并传出精确 sourceText', (tester) async {
    String? gotText;
    String? gotSource;
    int? gotStart;
    void cb(String t, {int? rangeStart, int? rangeEnd, String? sourceText}) {
      gotText = t;
      gotSource = sourceText;
      gotStart = rangeStart;
    }

    const initial = '第一段内容，重点结论在这里。\n\n第二段继续。';
    await tester.pumpWidget(_wrap(ChatMarkdown(data: initial, onCarryAsk: cb)));
    await tester.pumpAndSettle();

    final regionState = tester.state<SelectableRegionState>(find.byType(SelectableRegion));
    regionState.selectAll();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    // 模拟父组件 rebuild 与流式追加（选区文本 holder 不得被 build 重置）
    await tester.pumpWidget(_wrap(ChatMarkdown(
      data: '$initial 流式追加尾巴。',
      onCarryAsk: cb,
    )));
    await tester.pumpAndSettle();

    final ctx = tester.element(find.byType(SelectionArea));
    final selArea = tester.widget<SelectionArea>(find.byType(SelectionArea));
    final built = selArea.contextMenuBuilder!(ctx, regionState);
    expect(built, isA<AdaptiveTextSelectionToolbar>());
    final toolbar = built as AdaptiveTextSelectionToolbar;
    final askBtn = (toolbar.buttonItems ?? const <ContextMenuButtonItem>[]).firstWhere(
        (b) => b.label == '带着问' || b.label == 'Ask with this');
    expect(askBtn.onPressed, isNotNull, reason: 'rebuild/流式追加后「带着问」不得变灰禁用');
    askBtn.onPressed!();

    expect(gotText, isNotNull);
    expect(gotText, contains('重点结论在这里'));
    expect(gotSource, startsWith(initial));
    expect(gotStart, isNotNull);
  });

  testWidgets('回跳 highlightExcerpt + highlightStart 生成精确高亮 span', (tester) async {
    const full = '同一句内容在这里。\n\n中间隔开段落。\n\n同一句内容在这里。';
    final second = full.lastIndexOf('同一句内容在这里');
    await tester.pumpWidget(_wrap(ChatMarkdown(
      data: full,
      onCarryAsk: (_, {rangeStart, rangeEnd, sourceText}) {},
      highlightExcerpt: '同一句内容在这里',
      highlightStart: second,
      highlightTick: 1,
    )));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byKey(const ValueKey('carry-highlight-target')), findsWidgets);
  });
}
