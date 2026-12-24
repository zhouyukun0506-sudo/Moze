import 'package:flutter/services.dart';
import 'dart:ui' show PointerDeviceKind;
import 'package:openmausbot_flutter/features/iui/iui_trend.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/features/iui/iui_revision.dart';
import 'package:openmausbot_flutter/features/iui/iui_spec.dart';
import 'iui_native_answer_test.dart' show host;

void main() {
  testWidgets('read chart by drag, keyboard and pointer and update text',
      (t) async {
    await t.pumpWidget(host(const [
      {
        'kind': 'trend',
        'label': 'Hours',
        'id': 'hours',
        'points': [
          ['Mon', 1],
          ['Tue', 4],
          ['Wed', 3]
        ]
      },
      {'kind': 'text', 'text': '{{label:hours}} Minutes {{hours*60}}'}
    ]));
    final chart = find
        .descendant(
            of: find.byType(IuiTrend), matching: find.byType(GestureDetector))
        .first;
    expect(find.textContaining('Wed Minutes 180', findRichText: true),
        findsWidgets);
    await t.drag(chart, const Offset(-350, 0));
    await t.pumpAndSettle();
    expect(find.textContaining('Mon Minutes 60', findRichText: true),
        findsWidgets);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pumpAndSettle();
    expect(find.textContaining('Tue Minutes 240', findRichText: true),
        findsWidgets);
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(t.getCenter(chart) + const Offset(340, 0));
    await t.pumpAndSettle();
    expect(find.textContaining('Wed Minutes 180', findRichText: true),
        findsWidgets);
    await mouse.removePointer();
  });

  test('revision can reconstruct both versions without splitting family emoji',
      () {
    for (final pair in [
      ('周三 👨‍👩‍👧 20号', '周四 👨‍👩‍👦 21号'),
      ('', 'new'),
      ('same', 'same'),
      ('a' * 1300, 'b' * 1400)
    ]) {
      final d = revisionRuns(pair.$1, pair.$2);
      expect(d.where((r) => r.$1 <= 0).map((r) => r.$2).join(), pair.$1);
      expect(d.where((r) => r.$1 >= 0).map((r) => r.$2).join(), pair.$2);
      if (pair.$1.startsWith('周')) {
        expect(
            d.singleWhere((r) => r.$2.contains('👧')).$2, contains('👨‍👩‍👧'));
      }
    }
  });
  for (final w in [300, 750]) {
    testWidgets('live stream and state continuity $w', (t) async {
      await t.binding.setSurfaceSize(Size(w.toDouble(), 1100));
      addTearDown(() => t.binding.setSurfaceSize(null));
      const a =
          '{"kind":"answer","blocks":[{"kind":"range","id":"qty","min":1,"max":10,"label":"Servings","value":3},{"kind":"check","id":"ready","label":"Ready"}';
      final partial = streamingFlow('$a,{"kind":')!;
      await t.pumpWidget(host(partial['blocks'] as List));
      await t.tap(find.byType(Checkbox));
      t.widget<Slider>(find.byType(Slider)).onChanged!(7);
      await t.pumpAndSettle();
      final full = streamingFlow(
          '$a,{"kind":"result","id":"flour","label":"Flour","expr":"qty*75"},{"kind":"text","text":"Add {{flour}} g before {{time:800-qty}}."},{"kind":"text","text":"Ready to bake","when":"ready"}]}')!;
      await t.pumpWidget(host(full['blocks'] as List));
      await t.pumpAndSettle();
      expect(find.textContaining('Add 525 g before 13:13', findRichText: true),
          findsWidgets);
      expect(find.textContaining('Ready to bake', findRichText: true),
          findsWidgets);
      await t.tap(find.byType(Checkbox));
      await t.pumpAndSettle();
      expect(find.textContaining('Ready to bake', findRichText: true),
          findsNothing);
    });
    testWidgets('steps, revision modes and variable isolation $w', (t) async {
      await t.binding.setSurfaceSize(Size(w.toDouble(), 1100));
      addTearDown(() => t.binding.setSurfaceSize(null));
      const b = [
        {
          'kind': 'guide',
          'id': 'phase',
          'label': 'Prepare',
          'steps': ['Measure', 'Mix']
        },
        {'kind': 'text', 'when': 'phase-1', 'text': 'Add water'},
        {'kind': 'revision', 'before': 'Tuesday', 'after': 'Thursday'},
        {'kind': 'result', 'id': 'phase', 'expr': 7, 'fallback': 'Duplicate'},
      ];
      await t.pumpWidget(host(b, scale: w < 400 ? 1.6 : 1, dark: w > 400));
      expect(
          find.textContaining('Add water', findRichText: true), findsNothing);
      await t.tap(find.byTooltip('Next step'));
      await t.pumpAndSettle();
      expect(
          find.textContaining('Add water', findRichText: true), findsWidgets);
      expect(
          find.textContaining('Duplicate', findRichText: true), findsWidgets);
      await t.tap(find.text('Changes'));
      await t.pumpAndSettle();
      expect(t.widget<IuiRevision>(find.byType(IuiRevision)).mode, 2);
      await t.tap(find.byTooltip('Previous step'));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
    });
  }
}
