import 'dart:io';
import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart' as cupertino;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    hide GlobalMaterialLocalizations, GlobalCupertinoLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/bot_edit_page.dart';
import 'package:openmausbot_flutter/main.dart';
import 'package:openmausbot_flutter/widgets/moze_theme.dart';

import 'moze_chat_detail_flow_test.dart' show Fixture, message, native;

const _screen = ValueKey('chat-alignment-viewport');
const _out = String.fromEnvironment('MOZE_ROLE4_SHOTS');

Future<void> _capture(WidgetTester t, String label) async {
  if (_out.isEmpty) return;
  final host = t.renderObject<RenderRepaintBoundary>(find.byKey(_screen));
  await t.runAsync(() async {
    final shot = await host.toImage(pixelRatio: 1);
    try {
      final bytes = await shot.toByteData(format: ui.ImageByteFormat.png);
      await File('$_out/$label.png').writeAsBytes(bytes!.buffer.asUint8List());
    } finally {
      shot.dispose();
    }
  });
}

Future<void> _render(WidgetTester t, Widget child,
    {required Size size,
    bool dark = false,
    double scale = 1,
    bool desktop = false,
    bool reduced = false}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(RepaintBoundary(
      key: _screen,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: buildMozeTheme(dark ? Brightness.dark : Brightness.light,
            amoled: false,
            platform: desktop ? TargetPlatform.macOS : TargetPlatform.android),
        locale: const Locale('zh'),
        supportedLocales: const [Locale('zh')],
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          cupertino.GlobalCupertinoLocalizations.delegate,
        ],
        home: MediaQuery(
          data: MediaQueryData(
              size: size,
              textScaler: TextScaler.linear(scale),
              disableAnimations: reduced),
          child: child,
        ),
      )));
  await t.pumpAndSettle();
}

void main() {
  setUpAll(() async {
    final glyphs = FontLoader('MaterialIcons')
      ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
    await glyphs.load();
    if (_out.isNotEmpty && Platform.isMacOS) {
      final mono = File('/System/Library/Fonts/Menlo.ttc');
      if (await mono.exists()) {
        final font = FontLoader('monospace')
          ..addFont(
              Future.value((await mono.readAsBytes()).buffer.asByteData()));
        await font.load();
      }
    }
    for (final name in ['GoogleSans', 'NotoSansSC']) {
      final fonts = FontLoader(name)
        ..addFont(rootBundle.load('assets/fonts/$name-Variable.ttf'));
      await fonts.load();
    }
  });

  testWidgets(
      'Answered request shows the full response and can be reversed at 320dp / 200%',
      (t) async {
    const answer = '使用项目工作区的文件，完成后记得保留全部输出';
    const detail = '展开后保留说明。';
    final data = Fixture('card', [
      {
        ...message(1, ''),
        'card': {
          'title': '选择工作区',
          'answered': 'ok',
          'answeredText': answer,
          'detail': detail
        }
      },
    ]);
    await data.open(t, width: 320);
    await _render(t, const FlutterChatPage(threadId: 'card', botId: 'local'),
        size: const Size(320, 780), scale: 2);
    expect(find.text(answer), findsOneWidget);
    expect(t.getRect(find.text(answer)).right, lessThanOrEqualTo(320));
    expect(t.takeException(), isNull);
    await _capture(t, 'answer');
    await t.tap(find.text(answer));
    await t.pump();
    await t.pump(const Duration(milliseconds: 55));
    expect(find.text(detail), findsOneWidget);
    await t.tap(find.text(answer));
    await t.pumpAndSettle();
    expect(find.text(detail), findsNothing);
    await data.close(t);
  });

  for (final desktop in [false, true]) {
    testWidgets(
        'Code, quote, model and reply survive text reflow desktop=$desktop',
        (t) async {
      const code = 'print("中文和 English");';
      final taps = <String>[];
      await _render(
          t,
          Scaffold(
              body: SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const ChatMarkdown(
                          data:
                              '### 请检查输出\n\n> 选择合适的模型\n\n```dart\n$code\n```'),
                      const SizedBox(height: 18),
                      ChatComposerContextStrip(
                          showModelPill: true,
                          modelLabel: '本地模型',
                          onChooseModel: () => taps.add('model'),
                          goalMode: true,
                          onClearGoalMode: () => taps.add('goal'),
                          followUpMode: 'queue',
                          onClearFollowUpMode: () => taps.add('queue'),
                          replyPreview: '这是我的上一条消息。',
                          onCancelReply: () => taps.add('reply')),
                    ],
                  ))),
          size: desktop ? const Size(980, 660) : const Size(320, 780),
          scale: desktop ? 1 : 2,
          desktop: desktop,
          dark: desktop);
      expect(t.takeException(), isNull);
      expect(find.text(code), findsOneWidget);
      await _capture(t, desktop ? 'code-desktop' : 'code-mobile');
      await t.tap(find.byTooltip('取消回复'));
      await t.pumpAndSettle();
      await t.tap(find.text('本地模型'));
      await t.pumpAndSettle();
      expect(taps, ['reply', 'model']);
      expect(t.takeException(), isNull);
    });
  }
  for (final desktop in [false, true]) {
    testWidgets(
        'Bot edit retains the original draft at high text scale desktop=$desktop',
        (t) async {
      final messenger = t.binding.defaultBinaryMessenger;
      final methods = <String>[];
      messenger.setMockMethodCallHandler(native, (call) async {
        methods.add(call.method);
        if (call.method == 'getBotEditData')
          return {
            'name': '研究助手',
            'title': '学习和整理资料',
            'id': 'local',
            'description': '分析资料并归纳结论。',
            'soul': '用中文解释，保留英文关键词。',
            'defaultBot': true,
          };
        if (call.method == 'getBotModelCatalog') return {'instances': []};
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(native, null));
      await _render(t, const BotEditPage(botId: 'local'),
          size: desktop ? const Size(1200, 780) : const Size(320, 710),
          scale: desktop ? 1 : 2,
          desktop: desktop,
          dark: desktop);
      expect(t.takeException(), isNull);
      final name = find.byKey(const ValueKey('bot-edit-name'));
      expect(t.widget<TextField>(name).controller!.text, '研究助手');
      if (desktop) expect(t.getSize(name).width, lessThan(760));
      await _capture(t, desktop ? 'bot-desktop' : 'bot-mobile');
      await t.scrollUntilVisible(
          find.byKey(const ValueKey('bot-edit-model')), 240,
          scrollable: find.byType(Scrollable).first);
      await t.pumpAndSettle();
      expect(methods, isNot(contains('patchBotDetails')));
      expect(t.takeException(), isNull);
    });
  }
  testWidgets(
      'Jump to latest output obeys reduced motion and maintains a touch target',
      (t) async {
    var count = 0;
    Widget button(bool visible) => Material(
        child: Center(
            child: ChatScrollToBottomButton(
                visible: visible, onPressed: () => count++)));
    const size = Size(320, 580);
    await _render(t, button(false), size: size, reduced: true);
    await _render(t, button(true), size: size, reduced: true);
    final buttonFinder = find.byType(ChatScrollToBottomButton);
    expect(t.getSize(buttonFinder).shortestSide, greaterThanOrEqualTo(48));
    final opacity = find.descendant(
        of: buttonFinder, matching: find.byType(AnimatedOpacity));
    for (final widget in t.widgetList<AnimatedOpacity>(opacity)) {
      expect(widget.duration, Duration.zero);
    }
    await t.tap(buttonFinder);
    await t.pumpAndSettle();
    expect(count, 1);
  });
}
