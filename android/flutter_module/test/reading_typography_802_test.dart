import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/features/v081/delta_panels_801.dart';
import 'package:openmausbot_flutter/widgets/chat_markdown.dart';
import 'package:openmausbot_flutter/widgets/moze_chat_composer.dart';

TextStyle? _textStyleOfWidget(Widget w) {
  if (w is Text) return w.style;
  if (w is RichText) return w.text.style;
  return null;
}

void main() {
  testWidgets('输入框单行中文上下留白差 ≤2 逻辑像素，两行/四行/大字/窄分屏不溢出', (tester) async {
    for (final cfg in [
      (text: '今天讨论方案', width: 390.0, scale: 1.0),
      (text: '第一行中文输入\n第二行继续讨论', width: 390.0, scale: 1.0),
      (text: '一行\n两行\n三行\n四行草稿内容', width: 360.0, scale: 1.0),
      (text: '大字号单行文字', width: 320.0, scale: 1.6),
    ]) {
      final ctrl = TextEditingController(text: cfg.text);
      final focus = FocusNode();
      await tester.pumpWidget(MaterialApp(
        locale: const Locale('zh'),
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        supportedLocales: const [Locale('en'), Locale('zh')],
        theme: ThemeData(platform: TargetPlatform.iOS),
        home: Scaffold(
          body: MediaQuery(
            data: MediaQueryData(size: Size(cfg.width, 800), textScaler: TextScaler.linear(cfg.scale)),
            child: Center(
              child: SizedBox(
                width: cfg.width,
                child: MozeComposerField(
                  commands: MozeComposerCommands(
                    controller: ctrl, hasAttachments: false, hasThread: true,
                    busy: false, sending: false, followUp: false,
                    onSend: () {}, onStop: () {},
                  ),
                  focusNode: focus,
                  availableHeight: 800,
                ),
              ),
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: '${cfg.text} 不应产生溢出或布局异常');
      if (!cfg.text.contains('\n')) {
        final tfBox = tester.getRect(find.byType(TextField).first);
        final edBox = tester.getRect(find.byType(EditableText).first);
        final topGap = edBox.top - tfBox.top;
        final bottomGap = tfBox.bottom - edBox.bottom;
        expect((topGap - bottomGap).abs(), lessThanOrEqualTo(2.0),
            reason: '单行上下留白差 ≤2px：top=$topGap bottom=$bottomGap');
      }
      ctrl.dispose();
      focus.dispose();
    }
  });

  testWidgets('时间片面板去掉「我有几分钟？」重复标题，保留单行可用时间胶囊', (tester) async {
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('zh'),
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      supportedLocales: const [Locale('en'), Locale('zh')],
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 360,
            child: FifteenMinutesPanel(
              workspaceScope: 'local',
              nowMs: () => DateTime(2026, 12, 23, 12).millisecondsSinceEpoch,
              candidatesLoader: () => const [],
              busyLoader: () => const [],
              onOpenCandidate: (_) async {},
              onCompleteCandidate: (_) async => true,
              canComplete: (_) => false,
            ),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('我有几分钟？'), findsNothing);
    expect(find.byKey(const ValueKey('timefit-budget-row')), findsOneWidget);
    expect(find.text('5 分钟'), findsOneWidget);
    expect(find.text('30 分钟'), findsOneWidget);
    final rowRect = tester.getRect(find.byKey(const ValueKey('timefit-budget-row')));
    final labelRect = tester.getRect(find.text('可用时间'));
    final chipRect = tester.getRect(find.text('5 分钟'));
    expect(labelRect.top, greaterThanOrEqualTo(rowRect.top - 1));
    expect(labelRect.bottom, lessThanOrEqualTo(rowRect.bottom + 1));
    expect(labelRect.center.dy, closeTo(chipRect.center.dy, 12));
  });

  testWidgets('ChatMarkdown 正文字号与标题上下留白节奏符合规范', (tester) async {
    for (final p in [TargetPlatform.iOS, TargetPlatform.macOS]) {
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData(platform: p, colorSchemeSeed: Colors.blue),
        home: const Scaffold(
          body: SingleChildScrollView(
            child: Padding(
              padding: EdgeInsets.all(16),
              child: ChatMarkdown(data: '前文段落内容。\n\n# 核心结论标题\n\n后续正文内容。'),
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();
      final bodyFinder = find.byWidgetPredicate((w) =>
          (w is Text && (w.data?.contains('后续正文内容') ?? false)) ||
          (w is RichText && w.text.toPlainText().contains('后续正文内容')));
      final paraStyle = _textStyleOfWidget(tester.widget(bodyFinder.first))!;
      expect(paraStyle.fontSize, p == TargetPlatform.macOS ? 15.5 : 16.5,
          reason: '平台 $p 正文字号');

      final h1Box = tester.getRect(find.textContaining('核心结论标题', findRichText: true));
      final prevBox = tester.getRect(find.textContaining('前文段落内容', findRichText: true));
      final nextBox = tester.getRect(bodyFinder.first);
      final spaceAbove = h1Box.top - prevBox.bottom;
      final spaceBelow = nextBox.top - h1Box.bottom;
      expect(spaceAbove, greaterThan(spaceBelow),
          reason: '平台 $p 标题上留白($spaceAbove)应多于下到正文($spaceBelow)');
    }
  });
}
