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

  testWidgets(
      'ChatMessageActionRow folds Reply into More at 388dp 1.8x without overflow, keeps semantics, touch targets and text scaling',
      (tester) async {
    tester.view.physicalSize = const Size(420, 760);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    Offset? morePosition;
    var copiedCount = 0;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') copiedCount++;
        return null;
      },
    );
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null));

    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: const TextScaler.linear(1.8)),
        child: child!,
      ),
      home: Scaffold(
        body: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: ChatMessageActionRow(
            text: 'Synthetic answer text',
            onReply: () {},
            onRetry: () {},
            onHumanize: () {},
            onMore: (pos) => morePosition = pos,
          ),
        ),
      ),
    ));

    expect(tester.takeException(), isNull);
    final copyText = find.text('Copy');
    final moreText = find.text('More');
    expect(copyText, findsOneWidget);
    expect(moreText, findsOneWidget);
    expect(find.text('Reply'), findsNothing);

    // Text scaling stays enabled (1.8x) and touch targets keep >= 48dp.
    final copyParagraph = tester.renderObject(copyText);
    expect((copyParagraph as dynamic).textScaler, const TextScaler.linear(1.8));

    final copyRect = tester.getRect(
        find.ancestor(of: copyText, matching: find.byType(InkWell)));
    final moreRect = tester.getRect(
        find.ancestor(of: moreText, matching: find.byType(InkWell)));
    expect(copyRect.width, greaterThanOrEqualTo(48));
    expect(copyRect.height, greaterThanOrEqualTo(48));
    expect(moreRect.width, greaterThanOrEqualTo(48));
    expect(moreRect.height, greaterThanOrEqualTo(48));
    expect(copyRect.center.dy, closeTo(moreRect.center.dy, 1));
    expect(moreRect.right, lessThanOrEqualTo(404));

    expect(tester.getSemantics(copyText), isNotNull);
    expect(tester.getSemantics(moreText), isNotNull);

    await tester.tap(copyText);
    await tester.pump();
    expect(copiedCount, 1);
    expect(find.text('Copied'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(moreText);
    await tester.pump();
    expect(morePosition, isNotNull);

    await tester.pump(const Duration(seconds: 2));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'ChatMessageActionRow wraps at 280dp 2.0x without More so every action stays directly reachable',
      (tester) async {
    tester.view.physicalSize = const Size(280, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    for (final platform in [TargetPlatform.android, TargetPlatform.macOS]) {
      var replies = 0;
      var retries = 0;
      var humanizes = 0;
      var toggles = 0;
      var reverts = 0;
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData(platform: platform),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(2.0)),
          child: child!,
        ),
        home: Scaffold(
          body: ChatMessageActionRow(
            text: 'Wrapped actions',
            onReply: () => replies++,
            onRetry: () => retries++,
            onHumanize: () => humanizes++,
            isHumanized: true,
            onToggleOriginal: () => toggles++,
            onRevert: () => reverts++,
          ),
        ),
      ));

      expect(tester.takeException(), isNull);
      final minimum = platform == TargetPlatform.android ? 48.0 : 32.0;
      for (final label in [
        'Copy',
        'Reply',
        'Retry',
        'Re-humanize',
        'Show original',
        'Undo rewrite',
      ]) {
        final target = find.text(label);
        expect(target, findsOneWidget);
        final rect = tester.getRect(
            find.ancestor(of: target, matching: find.byType(InkWell)));
        expect(rect.width, greaterThanOrEqualTo(minimum));
        expect(rect.height, greaterThanOrEqualTo(minimum));
        expect(rect.right, lessThanOrEqualTo(280));
      }

      await tester.tap(find.text('Reply'));
      await tester.tap(find.text('Retry'));
      await tester.tap(find.text('Re-humanize'));
      await tester.tap(find.text('Show original'));
      await tester.tap(find.text('Undo rewrite'));
      await tester.pump();
      expect(replies, 1);
      expect(retries, 1);
      expect(humanizes, 1);
      expect(toggles, 1);
      expect(reverts, 1);
      expect(tester.takeException(), isNull);
    }
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'ChatMessageActionRow wraps Copy and More cleanly at ultra-narrow 180dp 2.0x',
      (tester) async {
    tester.view.physicalSize = const Size(180, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    var moreCalls = 0;
    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: const TextScaler.linear(2.0)),
        child: child!,
      ),
      home: Scaffold(
        body: ChatMessageActionRow(
          text: 'Ultra narrow',
          onReply: () {},
          onMore: (_) => moreCalls++,
        ),
      ),
    ));

    expect(tester.takeException(), isNull);
    final copyRect = tester.getRect(
        find.ancestor(of: find.text('Copy'), matching: find.byType(InkWell)));
    final moreRect = tester.getRect(
        find.ancestor(of: find.text('More'), matching: find.byType(InkWell)));
    expect(copyRect.width, greaterThanOrEqualTo(48));
    expect(copyRect.height, greaterThanOrEqualTo(48));
    expect(moreRect.width, greaterThanOrEqualTo(48));
    expect(moreRect.height, greaterThanOrEqualTo(48));
    expect(moreRect.top, greaterThanOrEqualTo(copyRect.bottom));

    await tester.tap(find.text('More'));
    await tester.pump();
    expect(moreCalls, 1);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
