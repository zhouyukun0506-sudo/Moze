import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmausbot_flutter/moze_selectable_text.dart';

void main() {
  testWidgets(
    'macOS keeps changing selectable copy as static text in SelectionArea',
    (tester) async {
      var value = 'before update';
      late StateSetter update;
      await tester.pumpWidget(MaterialApp(
        home: StatefulBuilder(builder: (context, setState) {
          update = setState;
          return Scaffold(body: MozeSelectableText(value));
        }),
      ));

      expect(find.byType(SelectionArea), findsOneWidget);
      expect(find.byType(SelectableText), findsNothing);
      expect(find.text('before update'), findsOneWidget);

      update(() => value = 'after update');
      await tester.pump();

      expect(find.text('after update'), findsOneWidget);
      expect(find.byType(SelectionArea), findsOneWidget);
      expect(find.byType(SelectableText), findsNothing);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  testWidgets(
    'Android keeps the existing SelectableText implementation',
    (tester) async {
      await tester.pumpWidget(const MaterialApp(
        home: Scaffold(body: MozeSelectableText('copy me')),
      ));

      expect(find.byType(SelectableText), findsOneWidget);
      expect(find.byType(SelectionArea), findsNothing);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );
}
