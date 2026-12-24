import 'dart:convert';
import 'package:openmausbot_flutter/core/moze_bridge.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/features/iui/iui_card.dart';
import 'package:openmausbot_flutter/widgets/moze_theme.dart';

const blocks = [
  {'kind': 'heading', 'text': 'Leave for the meeting'},
  {'kind': 'text', 'text': 'Arrive ten minutes before the 15:00 meeting.'},
  {
    'kind': 'range',
    'id': 'trip',
    'label': 'Journey',
    'min': 10,
    'max': 60,
    'value': 35,
    'divisions': 10,
    'unit': ' min'
  },
  {'kind': 'time', 'label': 'Leave by', 'expr': '890-trip'},
  {
    'kind': 'bar',
    'label': 'Return fare',
    'expr': 'trip*2',
    'max': 120,
    'unit': ' USD'
  },
  {'kind': 'check', 'label': 'Bring the contract'},
  {'kind': 'revision', 'before': 'Draft one', 'after': 'Final draft'},
  {'kind': 'detail', 'label': 'Why?', 'text': 'Travel margin'},
  {
    'kind': 'sketch',
    'label': 'Distance',
    'lines': [
      [0, 50, 100, 50],
      [0, 50, 'trip', 50]
    ]
  },
];

Widget host(List entries,
        {double scale = 1,
        bool dark = false,
        bool preview = false,
        bool persist = false,
        String id = 'msg'}) =>
    MaterialApp(
        theme: buildMozeTheme(dark ? Brightness.dark : Brightness.light,
            amoled: false),
        home: Scaffold(
            body: MediaQuery(
                data: MediaQueryData(textScaler: TextScaler.linear(scale)),
                child: SingleChildScrollView(
                    child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: FlutterIuiCard(
                            messageId: id,
                            rev: 0,
                            persistState: persist,
                            previewOnly: preview,
                            root: {'kind': 'answer', 'blocks': entries},
                            onPress: (_, __) async => fail('unexpected action'),
                            onPrompt: (_) => fail('unexpected prompt')))))));

void main() {
  testWidgets(
      'travel options recalculate and restore only for the same message',
      (tester) async {
    final saved = <String, Object?>{};
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(mozeFrontendChannel, (call) async {
      final key = call.arguments['key'] as String;
      if (call.method == 'saveWidgetState') {
        saved[key] = call.arguments['state'];
      }
      return saved[key] ?? <String, Object?>{};
    });
    addTearDown(
        () => messenger.setMockMethodCallHandler(mozeFrontendChannel, null));
    const travel = [
      {
        'kind': 'choice',
        'id': 'fare',
        'label': 'Travel',
        'options': [
          {'label': 'Rail', 'value': 90},
          {'label': 'Bus', 'value': 25}
        ]
      },
      {
        'kind': 'result',
        'label': 'Two tickets',
        'expr': 'fare*2',
        'unit': ' USD'
      },
    ];
    await tester.pumpWidget(host(travel, persist: true));
    await tester.pumpAndSettle();
    expect(find.text('180 USD'), findsOneWidget);
    await tester.tap(find.text('Bus'));
    await tester.pumpAndSettle();
    expect(find.text('50 USD'), findsOneWidget);
    expect(saved.keys.single, startsWith('answer-'));
    await tester.pumpWidget(host(travel, persist: true, id: 'second'));
    await tester.pumpAndSettle();
    expect(find.text('180 USD'), findsOneWidget);
    await tester.pumpWidget(host(travel, persist: true));
    await tester.pumpAndSettle();
    expect(find.text('50 USD'), findsOneWidget);
  });

  test(
      'incremental rendering keeps completed blocks, including quoted brackets, in their original slot',
      () {
    final raw = jsonEncode({
      'kind': 'answer',
      'blocks': [
        {'kind': 'text', 'text': 'quote " } ]'},
        ...blocks
      ]
    });
    final start = '```intelligence-ui\n';
    final partial = parseIuiMessageBlocks(
        start + raw.substring(0, raw.indexOf('Journey')),
        isStreaming: true);
    expect(partial.whereType<IuiSpecSegment>().single.spec['blocks'],
        hasLength(3));
    expect(partial.last, isA<IuiStreamingSegment>());
    final full = parseIuiMessageBlocks('$start$raw\n```', isStreaming: false);
    expect(full.whereType<IuiSpecSegment>().single.slot,
        partial.whereType<IuiSpecSegment>().single.slot);
    expect(streamingFlow('{"kind":"actions","blocks":[{}'), isNull);
    expect(iuiScopeStateKey(kind: 'answer', messageId: 'm'),
        isNot(iuiScopeStateKey(kind: 'tasks', messageId: 'm')));
  });
  for (final width in [304, 760]) {
    testWidgets('linked native controls and document state at $width',
        (tester) async {
      await tester.binding.setSurfaceSize(Size(width.toDouble(), 1500));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
          host(blocks, scale: width < 400 ? 1.55 : 1, dark: width > 400));
      expect(find.byType(Card), findsNothing);
      expect(find.text('14:15'), findsOneWidget);
      expect(find.text('70 USD'), findsOneWidget);
      expect(tester.getSize(find.byType(Slider)).width, lessThan(500));
      final slider = tester.widget<Slider>(find.byType(Slider));
      slider.onChanged!(60);
      slider.onChangeEnd!(60);
      await tester.pumpAndSettle();
      expect(find.text('13:50'), findsOneWidget);
      expect(find.text('120 USD'), findsOneWidget);
      await tester.tap(find.byType(Checkbox));
      await tester.pumpAndSettle();
      expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, true);
      await tester.tap(find.text('Original'));
      await tester.pumpAndSettle();
      expect(
          find.textContaining('Draft one', findRichText: true), findsWidgets);
      await tester.tap(find.byIcon(Icons.compare_arrows));
      await tester.pumpAndSettle();
      expect(find.textContaining('Final', findRichText: true), findsWidgets);
      await tester.tap(find.text('Why?'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Travel margin', findRichText: true),
          findsWidgets);
      await tester.pumpWidget(host(blocks, id: 'other', preview: true));
      expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, false);
      expect(tester.widget<Slider>(find.byType(Slider)).onChanged, isNull);
      expect(tester.takeException(), isNull);
    });
  }
  testWidgets(
      'bad inputs fall back individually without executing external actions',
      (tester) async {
    await tester.pumpWidget(host([
      {'kind': 'result', 'expr': '1/0', 'fallback': 'No result'},
      {'kind': 'html', 'html': '<script>', 'fallback': 'Unsupported'},
      {
        'kind': 'sketch',
        'label': 'invalid',
        'lines': [
          [0, 1, 2, 101]
        ],
        'fallback': 'Invalid drawing'
      },
      {'kind': 'time', 'label': 'Next day', 'expr': '1450'}
    ]));
    for (final text in [
      'Unsupported',
      'No result',
      'Invalid drawing',
      '00:10 (+1d)'
    ]) {
      expect(find.textContaining(text, findRichText: true), findsWidgets);
    }
  });
}
