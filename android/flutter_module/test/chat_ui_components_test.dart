import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/main.dart';

void main() {
  testWidgets('ChatEmptyWelcome renders quick prompts and triggers callback',
      (tester) async {
    String? picked;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ChatEmptyWelcome(
          title: 'Moze Assistant',
          onSelectPrompt: (prompt) => picked = prompt,
        ),
      ),
    ));

    expect(find.text('Moze Assistant'), findsOneWidget);
    expect(find.text('Summarize priorities'), findsOneWidget);
    await tester.tap(find.text('Summarize priorities'));
    await tester.pump();
    expect(picked, isNotNull);
    expect(picked!.contains('priorities'), isTrue);
  });

  testWidgets('ChatMessageActionRow copies text and triggers Reply',
      (tester) async {
    String? copied;
    var replied = false;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null));

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ChatMessageActionRow(
          text: 'Hello structured answer',
          onReply: () => replied = true,
        ),
      ),
    ));

    await tester.tap(find.text('Copy'));
    await tester.pump();
    expect(copied, 'Hello structured answer');
    expect(find.text('Copied'), findsOneWidget);

    await tester.tap(find.text('Reply'));
    await tester.pump();
    expect(replied, isTrue);

    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('message actions keep minimum touch area at large text',
      (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    for (final platform in [TargetPlatform.android, TargetPlatform.macOS]) {
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData(platform: platform),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(2)),
          child: child!,
        ),
        home: Scaffold(body: ChatMessageActionRow(
          text: 'Evidence text',
          onReply: () {},
          onHumanize: () {},
        )),
      ));
      final action = find.ancestor(of: find.text('Reply'), matching: find.byType(InkWell));
      final size = tester.getSize(action.first);
      final minimum = platform == TargetPlatform.android ? 48.0 : 32.0;
      expect(size.width, greaterThanOrEqualTo(minimum));
      expect(size.height, greaterThanOrEqualTo(minimum));
      expect(tester.takeException(), isNull);
    }
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('ChatComposerContextStrip shows model pill and reply quote',
      (tester) async {
    var modelOpened = false;
    var replyCancelled = false;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ChatComposerContextStrip(
          showModelPill: true,
          modelLabel: 'Gemini · High',
          onChooseModel: () => modelOpened = true,
          goalMode: true,
          onClearGoalMode: () {},
          followUpMode: null,
          onClearFollowUpMode: () {},
          replyPreview: 'Quoted message',
          onCancelReply: () => replyCancelled = true,
        ),
      ),
    ));

    expect(find.text('Gemini · High'), findsOneWidget);
    expect(find.text('Goal mode'), findsOneWidget);
    expect(find.text('Quoted message'), findsOneWidget);

    await tester.tap(find.text('Gemini · High'));
    await tester.pump();
    expect(modelOpened, isTrue);

    await tester.tap(find.byTooltip('Cancel reply'));
    await tester.pump();
    expect(replyCancelled, isTrue);
  });
}
