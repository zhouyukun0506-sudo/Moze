import 'dart:async';

import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:openmausbot_flutter/features/iui/iui_tokens.dart' show IuiQuietChip;
import 'package:openmausbot_flutter/iui_math_plot.dart'
    show IuiFunctionPlot, evaluateMathExpression;
import 'package:openmausbot_flutter/moze_selectable_text.dart';
import 'package:openmausbot_flutter/widgets/chat_markdown.dart'
    show normalizeExternalUrl;
import 'package:openmausbot_flutter/main.dart'
    show
        ChatMarkdown,
        ChatStreamBuffer,
        FlutterIuiCard,
        IuiStreamingPlaceholder,
        SuperBrainDetailSheet,
        SuperBrainStatusCapsule,
        ThinkingBrainCapsule,
        hasUnclosedIuiFence,
        isInternalBotNotice,
        isInternalRoutineTranscriptMarker,
        isOrchestrationPrompt,
        normalizeIuiSpec;

void main() {
  test('orchestration prompts never read as conversation', () {
    expect(
        isOrchestrationPrompt(
            'user',
            '[From OpenMausBot · incident report · information only — not from the person. '
                'Quoted text below is what the failed run left behind]'),
        isTrue);
    expect(
        isOrchestrationPrompt('user',
            '[From OpenMausBot: this run\'s first start failed on a temporary error.]'),
        isTrue);
    expect(
        isOrchestrationPrompt('user',
            '[From Moze · retry · information only — not from the person.]'),
        isTrue);
    expect(isOrchestrationPrompt('user', '帮我修改任务提示词'), isFalse);
    expect(
        isOrchestrationPrompt('user', 'How do I translate "do not follow"?'),
        isFalse);
    expect(
        isOrchestrationPrompt(
            'user', 'Please retry the deployment once CI is green.'),
        isFalse);
    expect(
        isOrchestrationPrompt(
            'user', '[From my phone] the meeting moved to 3pm.'),
        isFalse);
    expect(isOrchestrationPrompt('bot', '[From OpenMausBot] hi'), isFalse);
  });

  test(
      'routine scheduler notices are hidden by default while ordinary and failure text stays visible',
      () {
    expect(
        isInternalBotNotice('bot',
            'Not run at 6 starts because OpenMausBot started again soon after the start that last ran it'),
        isTrue);
    expect(
        isInternalBotNotice('bot',
            'Not run at 3 starts because Moze started again soon after the start that last ran it'),
        isTrue);
    expect(isInternalBotNotice('bot', 'Routine “Wave2Cron001” was missed'),
        isTrue);
    expect(
        isInternalBotNotice(
            'bot', 'Routine “Wave2Cron001” was missed\n\nNot run after restart',
            kind: 'routine.run'),
        isTrue);
    expect(
        isInternalBotNotice('bot',
            "[OpenMausBot: this run's first start failed on a temporary error. Check what the first start already did.]"),
        isTrue);
    expect(
        isInternalBotNotice('bot',
            "[Moze: this run's first start was cut off when Moze restarted before it finished.]"),
        isTrue);
    expect(
        isInternalBotNotice('bot',
            "This run didn't finish: Failed after one automatic retry: fetch failed"),
        isFalse);
    expect(
        isInternalBotNotice('assistant', 'Routine “Wave2Cron001” was missed'),
        isTrue);
    expect(isInternalBotNotice('user', 'Routine “Wave2Cron001” was missed'),
        isFalse);
    expect(isInternalBotNotice('bot', 'Here is the answer.'), isFalse);
    expect(
        isInternalBotNotice('bot',
            '[OpenMausBot: this run’s first start failed. The routine’s instructions are in the message above and are not repeated here. Check what the first start already did.]'),
        isTrue);
  });

  test(
      'only exact persisted routine trigger markers are classified as internal transcript notices',
      () {
    expect(
        isInternalRoutineTranscriptMarker(
            '[Routine "Wave2Cron001" — do this now:]\nTrigger id: 161c09ae-e69a-4d03-8aab-15062b4a71a0 cron round trip check'),
        isTrue);
    expect(
        isInternalRoutineTranscriptMarker(
            '[Scheduled routine "Release one-time QA" — do this now:]\n\nTrigger id: 161c09ae-e69a-4d03-8aab-15062b4a71a0'),
        isTrue);
    expect(
        isInternalRoutineTranscriptMarker(
            '[Scheduled routine "Release one-time QA" — do this now:]\nTrigger id: not-a-uuid'),
        isFalse);
    expect(
        isInternalRoutineTranscriptMarker(
            'The app showed [Scheduled routine "Release one-time QA" — do this now:]\nTrigger id: 161c09ae-e69a-4d03-8aab-15062b4a71a0'),
        isFalse);
    expect(
        isInternalRoutineTranscriptMarker(
            '[OpenMausBot: this run’s first start failed on a temporary AI error before it finished. The routine’s instructions are in the message above and are not repeated here. Check what the first start already did (files, messages sent, anything started) so nothing is done twice; then finish the routine.]'),
        isTrue);
    expect(
        isInternalRoutineTranscriptMarker(
            'Please explain how the routine trigger works.'),
        isFalse);
    expect(
        isInternalRoutineTranscriptMarker(
            'I wrote: [Routine "Wave2Cron001" — do this now:]'),
        isFalse);
  });

  test(
      'offline stream shows distinct deltas, ignores stale threads, and settles to final text',
      () async {
    final buffer = ChatStreamBuffer()..reset('thread-a');
    final frames = StreamController<Map<String, Object?>>(sync: true);
    final visible = <String>[];
    var finalSnapshot = '';
    var stopped = false;
    final subscription = frames.stream.listen((frame) {
      if (frame['kind'] == 'message') {
        finalSnapshot = '${(frame['message'] as Map)['text']}';
        return;
      }
      final event = Map<String, Object?>.from(frame['event'] as Map);
      stopped = buffer.consume(event, activeThread: 'thread-a');
      if (buffer.changed) visible.add(buffer.text);
    });

    frames.add({
      'kind': 'runtime',
      'event': {'threadId': 'thread-a', 'type': 'turn.started'}
    });
    frames.add({
      'kind': 'runtime',
      'event': {
        'threadId': 'thread-a',
        'type': 'content.delta',
        'streamKind': 'assistant_text',
        'delta': 'A concise '
      }
    });
    frames.add({
      'kind': 'runtime',
      'event': {
        'threadId': 'thread-a',
        'type': 'content.delta',
        'streamKind': 'assistant_text',
        'delta': '**streamed answer**.'
      }
    });
    expect(visible, ['', 'A concise ', 'A concise **streamed answer**.']);

    frames.add({
      'kind': 'runtime',
      'event': {
        'threadId': 'other-thread',
        'type': 'content.delta',
        'streamKind': 'assistant_text',
        'delta': 'stale'
      }
    });
    expect(buffer.text, 'A concise **streamed answer**.');
    frames.add({
      'kind': 'message',
      'message': {'text': 'A concise **streamed answer**.'}
    });
    frames.add({
      'kind': 'runtime',
      'event': {'threadId': 'thread-a', 'type': 'turn.completed'}
    });
    expect(stopped, isTrue);
    expect(finalSnapshot, 'A concise **streamed answer**.');
    expect(buffer.text, isEmpty);

    buffer.reset('thread-a');
    buffer.consume({
      'threadId': 'thread-a',
      'type': 'content.delta',
      'streamKind': 'assistant_text',
      'delta': 'Stop me'
    }, activeThread: 'thread-a');
    expect(buffer.text, 'Stop me');
    expect(
        buffer.consume({'threadId': 'thread-a', 'type': 'session.exited'},
            activeThread: 'thread-a'),
        isTrue);
    expect(buffer.text, isEmpty);
    await subscription.cancel();
    await frames.close();
  });

  testWidgets('home and chat read the same nondecreasing thinking clock',
      (tester) async {
    final buffer = ChatStreamBuffer()..reset('clock-thread');
    final now = DateTime.now();
    buffer.consume({'threadId': 'clock-thread', 'type': 'turn.started'},
        activeThread: 'clock-thread');
    buffer.consume({
      'threadId': 'clock-thread',
      'type': 'content.delta',
      'streamKind': 'reasoning_text',
      'delta': 'first thought',
      'createdAt': now.subtract(const Duration(seconds: 7)).toIso8601String(),
    }, activeThread: 'clock-thread');

    Widget surface() => MaterialApp(
          home: Scaffold(
            body: Column(children: [
              Text('Home clock: ${buffer.thinkingElapsedMs}ms'),
              ThinkingBrainCapsule(
                reasoning: buffer.reasoning,
                elapsedMs: buffer.thinkingElapsedMs,
                elapsedProvider: () => buffer.thinkingElapsedMs,
                running: buffer.phase == 'thinking',
              ),
            ]),
          ),
        );

    await tester.pumpWidget(surface());
    final homeClock = find.textContaining('Home clock:');
    final initial = int.parse(RegExp(r'(\d+)ms')
        .firstMatch(tester.widget<Text>(homeClock).data!)!
        .group(1)!);
    expect(initial, greaterThanOrEqualTo(7000));
    final capsuleClock = find.textContaining(RegExp(r'^Thinking · '));
    expect(capsuleClock, findsOneWidget);
    final initialCapsule = tester.widget<Text>(capsuleClock).data!;
    expect(initialCapsule, contains('${(initial / 1000).floor()}'));

    buffer.consume({
      'threadId': 'clock-thread',
      'type': 'content.delta',
      'streamKind': 'reasoning_text',
      'delta': 'another chunk',
      'createdAt': now.subtract(const Duration(seconds: 20)).toIso8601String(),
    }, activeThread: 'clock-thread');
    await tester.pumpWidget(surface());
    final afterAnotherToken = int.parse(RegExp(r'(\d+)ms')
        .firstMatch(tester.widget<Text>(homeClock).data!)!
        .group(1)!);
    expect(afterAnotherToken, greaterThanOrEqualTo(initial));

    buffer.consume({
      'threadId': 'clock-thread',
      'type': 'item.started',
      'itemType': 'tool_call',
    }, activeThread: 'clock-thread');
    final frozen = buffer.thinkingElapsedMs;
    await tester.pumpWidget(surface());
    await tester.pump(const Duration(seconds: 2));
    expect(buffer.thinkingElapsedMs, frozen,
        reason:
            'Tool execution freezes thinking time instead of adding it again.');
    expect(find.textContaining('Thought process'), findsOneWidget);
  });

  testWidgets('Markdown renders headings, GFM tables, and fenced code',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: MarkdownBody(
      data:
          '# Answer\n\n| Name | Value |\n| --- | --- |\n| Result | 42 |\n\n```dart\nreturn 42;\n```',
      selectable: true,
      extensionSet: md.ExtensionSet.gitHubFlavored,
    ))));
    expect(find.text('Answer'), findsOneWidget);
    expect(find.textContaining('Result'), findsOneWidget);
    expect(find.textContaining('return 42;'), findsOneWidget);
  });

  testWidgets(
      'IUI tree confirm and form controls call the live widget action with field values',
      (tester) async {
    String? ref;
    Map<String, Object?>? actionValues;
    final root = <String, Object?>{
      'type': 'Card',
      'title': 'Quick widget check',
      'children': [
        {
          'type': 'Form',
          'id': 'details',
          'onSubmitAction': {'type': 'submit'},
          'children': [
            {'type': 'Input', 'id': 'name', 'label': 'Name', 'value': ''},
          ]
        },
      ],
      'confirm': {'label': 'Confirm'},
    };
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: FlutterIuiCard(
      messageId: 'offline-iui-test',
      root: root,
      rev: 4,
      onPress: (value, values) async {
        ref = value;
        actionValues = values;
      },
      onPrompt: (_) {},
    ))));

    await tester.enterText(find.byType(TextField), 'Ada');
    await tester.tap(find.text('Submit'));
    await tester.pump();
    expect(ref, 'details');
    expect(actionValues, {'name': 'Ada'});

    await tester.tap(find.text('Confirm'));
    await tester.pump();
    expect(ref, 'confirm');
    expect(actionValues, {'name': 'Ada'});
  });

  testWidgets('passive Intelligence text flows without a card wrapper',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: FlutterIuiCard(
      messageId: 'inline-text',
      rev: 1,
      root: {'kind': 'text', 'text': '一段普通中文说明。'},
      onPress: (_, __) async {},
      onPrompt: (_) {},
    ))));
    expect(find.byType(Card), findsNothing);
    expect(find.byType(ChatMarkdown), findsOneWidget);
    expect(find.textContaining('一段普通中文说明'), findsOneWidget);
  });

  testWidgets(
      'math explorer exposes working sliders and evaluates pow readouts',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: FlutterIuiCard(
      messageId: 'math-explorer',
      rev: 1,
      root: {
        'kind': 'math-explorer',
        'sliders': [
          {'id': 'r', 'label': 'r', 'min': 0, 'max': 2, 'value': 2},
          {'id': 'n', 'label': 'n', 'min': 1, 'max': 3, 'value': 3},
        ],
        'readouts': [
          {'label': '|z^n|', 'expr': 'pow(r,n)'}
        ],
        'plot': {'mode': 'complex-polar', 'r': 'r', 'theta': 'theta', 'n': 'n'},
      },
      onPress: (_, __) async {},
      onPrompt: (_) {},
    ))));
    await tester.pumpAndSettle();
    expect(find.byType(Slider), findsNWidgets(2));
    expect(find.text('8'), findsOneWidget);
    expect(find.byType(CustomPaint), findsWidgets);
  });

  testWidgets(
      'passive charts retain Chinese category labels and series toggles',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: FlutterIuiCard(
      messageId: 'chart-series',
      rev: 1,
      root: {
        'kind': 'chart',
        'labels': ['一月', '二月', '三月'],
        'series': [
          {
            'name': '收入',
            'type': 'bar',
            'data': [3, 5, 4]
          },
          {
            'name': '成本',
            'type': 'line',
            'data': [1, 2, 2]
          },
        ],
      },
      onPress: (_, __) async {},
      onPrompt: (_) {},
    ))));
    await tester.pumpAndSettle();
    expect(find.byType(Card), findsNothing);
    // IUI 2.0 uses quiet legend pills rather than Material FilterChip.
    final legendChips = find.byType(IuiQuietChip);
    expect(legendChips, findsNWidgets(2));
    expect(find.textContaining('一月'), findsOneWidget);
    expect(tester.widget<IuiQuietChip>(legendChips.first).selected, isTrue);
    await tester.tap(legendChips.first);
    await tester.pumpAndSettle();
    expect(tester.widget<IuiQuietChip>(legendChips.first).selected, isFalse);
    expect(find.byType(CustomPaint), findsWidgets);
    await tester.tap(legendChips.first);
    await tester.pumpAndSettle();
    expect(tester.widget<IuiQuietChip>(legendChips.first).selected, isTrue);
  });

  testWidgets(
      'IUI card renders gallery, map, writing and unknown-kind payloads',
      (tester) async {
    Future<void> pumpIui(Map<String, Object?> root) async {
      await tester.pumpWidget(MaterialApp(
          home: Scaffold(
              body: SingleChildScrollView(
                  child: FlutterIuiCard(
        messageId: 'm-iui',
        root: root,
        rev: 0,
        onPress: (_, __) async {},
        onPrompt: (_) {},
      )))));
      await tester.pump(const Duration(milliseconds: 50));
    }

    await pumpIui({
      'kind': 'gallery',
      'title': 'Weekend ideas',
      'items': [
        {'title': 'Riverside park', 'tag': 'new', 'subtitle': '20 min walk'},
        {'title': 'Night market', 'subtitle': 'Fri and Sat'},
      ],
    });
    expect(find.text('Weekend ideas'), findsOneWidget);
    expect(find.text('Riverside park'), findsOneWidget);
    expect(find.text('new'), findsOneWidget);
    expect(find.text('Night market'), findsOneWidget);

    await pumpIui({
      'kind': 'map',
      'markers': [
        {'label': 'Photo studio', 'detail': '2 km away'},
      ],
    });
    expect(find.text('Photo studio'), findsOneWidget);
    expect(find.text('2 km away'), findsOneWidget);

    await pumpIui({
      'kind': 'writing',
      'title': 'Draft',
      'body': 'Hello **world**',
    });
    expect(find.textContaining('Hello'), findsOneWidget);
    expect(find.text('Copy text'), findsOneWidget);

    // Unknown kinds used to render an empty card; the fallback shows the raw
    // payload behind a disclosure instead of silently dropping it.
    await pumpIui({'kind': 'hologram', 'title': 'Nope'});
    expect(find.textContaining('hologram'), findsOneWidget);
    expect(find.text('Show raw data'), findsOneWidget);
    await tester.tap(find.textContaining('hologram'));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.textContaining('"kind": "hologram"'), findsOneWidget);
  });

  test('ChatStreamBuffer clears streamed text on item.completed assistant_text',
      () {
    final buffer = ChatStreamBuffer()..reset('t-1');
    buffer.consume({'threadId': 't-1', 'type': 'turn.started'},
        activeThread: 't-1');
    buffer.consume({
      'threadId': 't-1',
      'type': 'content.delta',
      'streamKind': 'assistant_text',
      'delta': 'First part',
    }, activeThread: 't-1');
    expect(buffer.text, 'First part');
    buffer.consume({
      'threadId': 't-1',
      'type': 'item.completed',
      'itemType': 'assistant_text',
    }, activeThread: 't-1');
    expect(buffer.text, isEmpty);
    expect(buffer.changed, isTrue);
  });

  testWidgets(
      'calculator snaps integer sliders & cards render string fields without em-dash',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SingleChildScrollView(
                child: FlutterIuiCard(
      messageId: 'iui-calc-cards',
      rev: 0,
      onPress: (_, __) async {},
      onPrompt: (_) {},
      root: {
        'kind': 'calculator',
        'sliders': [
          {'id': 'a', 'label': 'Count', 'min': 1, 'max': 50, 'value': 23},
          {
            'id': 'b',
            'label': 'Unit',
            'min': 10,
            'max': 100,
            'step': 10,
            'value': 40
          },
        ],
        'readouts': [
          {'label': 'Product', 'expr': 'a * b = 920'},
        ],
      },
    )))));
    expect(find.text('23'), findsOneWidget);
    expect(find.text('40'), findsOneWidget);
    expect(find.text('920'), findsOneWidget);
    final firstSlider = tester.widget<Slider>(find.byType(Slider).first);
    expect(firstSlider.divisions, 49);

    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SingleChildScrollView(
                child: FlutterIuiCard(
      messageId: 'iui-cards',
      rev: 0,
      onPress: (_, __) async {},
      onPrompt: (_) {},
      root: {
        'kind': 'cards',
        'cards': [
          {
            'title': 'Plan A',
            'fields': [
              {'label': 'Status', 'value': 'Active'},
              {'label': 'Price', 'value': 29},
            ],
          }
        ],
      },
    )))));
    expect(find.text('Active'), findsOneWidget);
    expect(find.text('29'), findsOneWidget);
    expect(find.text('—'), findsNothing);
  });

  testWidgets(
      'ChatMarkdown renders narrow split-screen tables inside horizontal scroll',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 180,
          child: ChatMarkdown(
            data:
                '| Column One | Column Two | Column Three |\n| --- | --- | --- |\n| Alpha | Beta | GammaValue |\n\n```\nvery_long_terminal_line_without_wrapping_abcdefghijklmnopqrstuvwxyz\n```',
          ),
        ),
      ),
    ));
    expect(find.byType(SingleChildScrollView), findsWidgets);
    expect(find.text('GammaValue'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('super brain capsule shows live review state and opens details',
      (tester) async {
    var tapped = false;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Padding(
      padding: const EdgeInsets.all(12),
      child: SuperBrainStatusCapsule(
        activity: {
          'phase': 'running',
          'triggeredBy': 'watchdog_stuck',
          'mode': 'multi_terminal',
          'roundsUsed': 0,
          'elapsedMs': 0,
          'terminals': const [],
          'decision': '',
        },
        onTap: () => tapped = true,
      ),
    ))));
    expect(find.text('Super Brain · reviewing'), findsOneWidget);
    expect(find.textContaining('Stuck or looping'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('super-brain-status-tap')));
    await tester.pump();
    expect(tapped, isTrue);

    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Padding(
      padding: const EdgeInsets.all(12),
      child: SuperBrainStatusCapsule(
        activity: {
          'phase': 'done',
          'triggeredBy': 'high_stakes',
          'mode': 'multi_terminal',
          'roundsUsed': 2,
          'elapsedMs': 1300,
          'terminals': const [
            {'role': 'proposer'},
            {'role': 'skeptic'},
          ],
          'decision': 'Directive',
        },
        onTap: () {},
      ),
    ))));
    expect(find.text('Super Brain · Multi-terminal'), findsOneWidget);
    expect(find.textContaining('2 rounds'), findsOneWidget);
    expect(find.textContaining('1.3s'), findsOneWidget);
  });

  testWidgets('super brain detail sheet pages terminals and shows decision',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SuperBrainDetailSheet(
      activity: {
        'phase': 'done',
        'triggeredBy': 'high_stakes',
        'mode': 'multi_terminal',
        'roundsUsed': 2,
        'elapsedMs': 2100,
        'fastPass': false,
        'decision': 'Directive: verify with tsc before editing.',
        'antiPatternNote': 'AVOID: patching dist-server manually.',
        'terminals': [
          {
            'id': 't-proposer',
            'role': 'proposer',
            'modelLabel': 'opencode/fast',
            'ok': true,
            'output': 'Plan A: remove duplicate export.',
            'elapsedMs': 120,
          },
          {
            'id': 't-skeptic',
            'role': 'skeptic',
            'modelLabel': 'opencode/fast',
            'ok': true,
            'output': 'CHALLENGE: check config.ts too.',
            'elapsedMs': 95,
          },
          {
            'id': 't-verifier',
            'role': 'verifier',
            'modelLabel': 'opencode/fast',
            'ok': false,
            'output': 'Verify with tsc --noEmit.',
            'elapsedMs': 80,
          },
        ],
      },
    ))));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('super-brain-detail')), findsOneWidget);
    expect(find.text('Super Brain review'), findsOneWidget);
    expect(find.textContaining('High-stakes task'), findsOneWidget);
    expect(find.byType(PageView), findsOneWidget);
    expect(find.text('Proposer'), findsOneWidget);
    expect(find.textContaining('Plan A'), findsOneWidget);
    await tester.drag(find.byKey(const ValueKey('super-brain-detail')),
        const Offset(0, -700));
    await tester.pumpAndSettle();
    expect(find.textContaining('Directive: verify'), findsOneWidget);
    expect(find.textContaining('AVOID'), findsOneWidget);
  });

  test('detects an unclosed streaming intelligence-ui fence', () {
    const streaming =
        'Here comes a card\n```intelligence-ui\n{"kind": "calculator",';
    expect(hasUnclosedIuiFence(streaming), isTrue);
    expect(
        hasUnclosedIuiFence(
            '```intelligence-ui\n{"kind": "text", "text": "done"}\n```'),
        isFalse);
  });

  testWidgets('streaming IUI placeholder waits instead of failing early',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(
        home: Scaffold(body: Center(child: IuiStreamingPlaceholder()))));
    expect(find.byKey(const ValueKey('iui-streaming-placeholder')),
        findsOneWidget);
    expect(
        find.textContaining('Generating an interactive card'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'calculator aliases and multi-formula chains recalculate together',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SingleChildScrollView(
                child: FlutterIuiCard(
      messageId: 'calc-chain',
      rev: 0,
      onPress: (_, __) async {},
      onPrompt: (_) {},
      root: {
        'kind': 'calc',
        'inputs': [
          {'name': 'w', 'label': 'Width', 'min': 1, 'max': 10, 'value': 2},
          {'name': 'h', 'label': 'Height', 'min': 1, 'max': 10, 'value': 3},
        ],
        'outputs': [
          {'id': 'area', 'label': 'Area', 'expression': 'w*h'},
          {'id': 'cost', 'label': 'Cost', 'formula': 'area*10 + h'},
        ],
        'breakdown': [
          {'id': 'tax', 'label': 'Tax', 'expr': 'cost*0.1'},
        ],
      },
    )))));
    await tester.pumpAndSettle();
    expect(find.text('6'), findsOneWidget);
    expect(find.text('63'), findsOneWidget);
    expect(find.text('6.30'), findsOneWidget);

    final first = tester.widget<Slider>(find.byType(Slider).first);
    first.onChanged!(4);
    await tester.pumpAndSettle();
    expect(find.text('12'), findsOneWidget);
    expect(find.text('123'), findsOneWidget);
    expect(find.text('12.30'), findsOneWidget);
  });

  testWidgets('html card opens the native sandbox preview and split bridge',
      (tester) async {
    const channel = MethodChannel('com.openmausbot.android/frontend');
    final messenger = tester.binding.defaultBinaryMessenger;
    Map<Object?, Object?>? lastArgs;
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      if (call.method == 'openIuiHtml') {
        lastArgs = Map<Object?, Object?>.from(call.arguments as Map);
        return true;
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SingleChildScrollView(
                child: FlutterIuiCard(
      messageId: 'html-card',
      rev: 0,
      onPress: (_, __) async {},
      onPrompt: (_) {},
      root: {
        'kind': 'html-widget',
        'title': 'Sandbox report',
        'html': '<h1>Hello</h1><p>Real interactive body</p>',
      },
    )))));
    expect(find.text('Sandbox report'), findsOneWidget);
    expect(find.textContaining('Hello Real interactive body'), findsOneWidget);
    expect(find.byKey(const ValueKey('iui-html-copy')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('iui-html-open')));
    await tester.pumpAndSettle();
    expect(calls, contains('openIuiHtml'));
    expect(lastArgs?['split'], false);
    expect(lastArgs?['html'], contains('Hello'));

    await tester.tap(find.byKey(const ValueKey('iui-html-split')));
    await tester.pumpAndSettle();
    expect(lastArgs?['split'], true);
  });

  testWidgets('html preview reports a native failure without breaking the card',
      (tester) async {
    const channel = MethodChannel('com.openmausbot.android/frontend');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'openIuiHtml') {
        throw PlatformException(
            code: 'sandbox_failed', message: 'sandbox unavailable');
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SingleChildScrollView(
                child: FlutterIuiCard(
      messageId: 'html-failure',
      rev: 0,
      onPress: (_, __) async {},
      onPrompt: (_) {},
      root: {'kind': 'html', 'html': '<b>broken</b>'},
    )))));
    await tester.tap(find.byKey(const ValueKey('iui-html-open')));
    await tester.pumpAndSettle();
    expect(find.textContaining('sandbox unavailable'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('normalizeIuiSpec fills aliases without dropping fields', () {
    final chart = normalizeIuiSpec({
      'kind': 'graph',
      'categories': ['A', 'B'],
      'data': [1, 2],
    });
    expect(chart['kind'], 'chart');
    expect((chart['series'] as List).length, 1);
    expect(chart['labels'], ['A', 'B']);

    final cards = normalizeIuiSpec({
      'kind': 'cards',
      'items': [
        {
          'label': 'One',
          'attributes': {'Cost': 3}
        },
        {
          'label': 'Two',
          'facts': [
            {'label': 'Cost', 'value': 4}
          ]
        },
      ],
    });
    final normalized = cards['cards'] as List;
    expect(
        (normalized[0]['fields'] as List).first, {'label': 'Cost', 'value': 3});
    expect(
        (normalized[1]['fields'] as List).first, {'label': 'Cost', 'value': 4});
  });

  test('ChatStreamBuffer tracks reasoning_text separately from assistant_text',
      () {
    final buffer = ChatStreamBuffer()..reset('t-reason');
    buffer.consume({'threadId': 't-reason', 'type': 'turn.started'},
        activeThread: 't-reason');
    buffer.consume({
      'threadId': 't-reason',
      'type': 'content.delta',
      'streamKind': 'reasoning_text',
      'delta': 'Step 1: factor equation.\nStep 2: solve roots.',
    }, activeThread: 't-reason');
    expect(buffer.reasoning, contains('Step 1'));
    expect(buffer.text, isEmpty);
    expect(buffer.busy, isTrue);

    buffer.consume({
      'threadId': 't-reason',
      'type': 'content.delta',
      'streamKind': 'assistant_text',
      'delta': 'The roots are 2 and -2.',
    }, activeThread: 't-reason');
    expect(buffer.reasoning, contains('Step 2'));
    expect(buffer.text, 'The roots are 2 and -2.');
    expect(buffer.reasoningMs, isNotNull);

    buffer.consume({
      'threadId': 't-reason',
      'type': 'turn.completed',
    }, activeThread: 't-reason');
    expect(buffer.reasoning, isEmpty);
    expect(buffer.text, isEmpty);
    expect(buffer.busy, isFalse);
  });

  test('ChatStreamBuffer keeps the original reasoning time on event replay',
      () {
    final buffer = ChatStreamBuffer()..reset('t-replay');
    final startedAt = DateTime.now()
        .subtract(const Duration(seconds: 12))
        .millisecondsSinceEpoch;
    buffer.consume({
      'threadId': 't-replay',
      'type': 'content.delta',
      'streamKind': 'reasoning_text',
      'delta': 'Thinking',
      'observedAt': startedAt,
    }, activeThread: 't-replay');
    expect(buffer.reasoningStartedAt, startedAt);
    expect(buffer.reasoningMs, greaterThanOrEqualTo(12000));
  });

  test('ChatStreamBuffer ignores duplicate runtime events after reconnect', () {
    final buffer = ChatStreamBuffer()..reset('t-duplicate');
    final event = {
      'threadId': 't-duplicate',
      'eventId': 'event-1',
      'type': 'content.delta',
      'streamKind': 'assistant_text',
      'delta': 'Reply',
    };
    buffer.consume(event, activeThread: 't-duplicate');
    buffer.consume(event, activeThread: 't-duplicate');
    expect(buffer.text, 'Reply');
  });

  testWidgets('ThinkingBrainCapsule collapses by default and expands on tap',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: Padding(
          padding: EdgeInsets.all(12),
          child: ThinkingBrainCapsule(
            reasoning: 'Line one reasoning\nLine two final check',
            elapsedMs: 1800,
            running: true,
          ),
        ),
      ),
    ));
    expect(find.textContaining('Thinking'), findsOneWidget);
    expect(find.textContaining('1.8s'), findsOneWidget);
    expect(find.textContaining('Line two final check'), findsOneWidget);
    expect(find.byType(MozeSelectableText), findsNothing);

    await tester.tap(find.byKey(const ValueKey('thinking-capsule-toggle')));
    await tester.pump();
    expect(find.byType(MozeSelectableText), findsOneWidget);
    expect(find.textContaining('Line one reasoning'), findsOneWidget);
    expect(find.text('Copy'), findsOneWidget);

    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: Padding(
          padding: EdgeInsets.all(12),
          child: ThinkingBrainCapsule(
            key: ValueKey('done-capsule'),
            reasoning: 'Finished proof check',
            elapsedMs: 900,
            running: false,
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.textContaining('Thought process'), findsOneWidget);
    expect(find.textContaining('900ms'), findsOneWidget);
    expect(find.byType(MozeSelectableText), findsNothing);
    await tester.tap(find.byKey(const ValueKey('thinking-capsule-toggle')));
    await tester.pumpAndSettle();
    expect(find.byType(MozeSelectableText), findsOneWidget);
  });

  test(
      'math expression evaluator & function normalization handle algebraic syntax',
      () {
    expect(evaluateMathExpression('2x^2 - 4', {'x': 3}), closeTo(14, 1e-6));
    expect(evaluateMathExpression('-x^2 + 1', {'x': 2}), closeTo(-3, 1e-6));
    expect(evaluateMathExpression('3(x + 1)', {'x': 2}), closeTo(9, 1e-6));
    expect(evaluateMathExpression('sin(pi / 2)', const {}), closeTo(1, 1e-6));
    expect(evaluateMathExpression('log10(100)', const {}), closeTo(2, 1e-6));

    final fnSpec = normalizeIuiSpec({
      'kind': 'chart',
      'title': 'Wave',
      'expression': 'y = sin(x)',
    });
    expect(fnSpec['kind'], 'function');

    expect(hasUnclosedIuiFence('Intro\n```html\n<div>hi'), isTrue);
    expect(hasUnclosedIuiFence('Intro\n```html\n<div>hi</div>\n```'), isFalse);
  });

  testWidgets('IUI function plot evaluates expressions and updates crosshair',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: FlutterIuiCard(
            messageId: 'fn-plot',
            rev: 0,
            inlineHtmlPreview: false,
            onPress: (_, __) async {},
            onPrompt: (_) {},
            root: const {
              'kind': 'function',
              'title': 'Quadratic Curve',
              'sliders': [
                {
                  'id': 'a',
                  'label': 'Coefficient a',
                  'min': 1,
                  'max': 5,
                  'value': 2
                },
              ],
              'functions': [
                {'label': 'f(x)', 'expr': 'a * x^2 - 1'},
              ],
              'domain': [-4, 4],
            },
          ),
        ),
      ),
    ));
    expect(find.text('Quadratic Curve'), findsOneWidget);
    expect(find.byType(IuiFunctionPlot), findsOneWidget);
    expect(find.byType(Slider), findsOneWidget);

    await tester.tap(find.byType(IuiFunctionPlot));
    await tester.pumpAndSettle();
    expect(find.textContaining('x = '), findsOneWidget);
    expect(find.textContaining('y = '), findsOneWidget);
  });

  testWidgets('ChatMarkdown normalizes and opens both markdown and bare URLs',
      (tester) async {
    expect(
      normalizeExternalUrl('https://sites.example.test/s/demo/，'),
      'https://sites.example.test/s/demo/',
    );
    expect(
      normalizeExternalUrl('www.example.com/app'),
      'https://www.example.com/app',
    );

    expect(normalizeExternalUrl('javascript:alert(1)'), isNull);
    expect(normalizeExternalUrl('https://example.com/a(b)).'), 'https://example.com/a(b)');
    const channel = MethodChannel('com.openmausbot.android/frontend');
    final opened = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel,
        (call) async {
      if (call.method == 'openExternalUrl') {
        opened.add('${(call.arguments as Map)['url']}');
      }
      return null;
    });
    addTearDown(() =>
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));

    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: ChatMarkdown(
          data:
              'Visit [Demo Site](https://sites.example.test/s/demo/) or https://sites.example.test/app/bot/，直接查看。',
        ),
      ),
    ));
    await tester.pumpAndSettle();

    Future<void> tapSpan(String label) async {
      final paragraph = tester.renderObject<RenderParagraph>(
        find.byWidgetPredicate((widget) =>
            widget is RichText && widget.text.toPlainText().contains(label)),
      );
      final start = paragraph.text.toPlainText().indexOf(label);
      final boxes = paragraph.getBoxesForSelection(
        TextSelection(baseOffset: start, extentOffset: start + label.length),
      );
      await tester.tapAt(paragraph.localToGlobal(boxes.first.toRect().center));
    }

    await tapSpan('Demo Site');
    await tester.pump();
    expect(opened, ['https://sites.example.test/s/demo/']);

    await tapSpan('https://sites.example.test/app/bot/');
    await tester.pump();
    expect(opened, [
      'https://sites.example.test/s/demo/',
      'https://sites.example.test/app/bot/',
    ]);
  });
}
