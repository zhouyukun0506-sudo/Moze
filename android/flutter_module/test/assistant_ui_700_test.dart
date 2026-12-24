import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/widgets/moze_display_title.dart';
import 'package:openmausbot_flutter/features/v070/v070_ui_common.dart';

void main() {
  test('attachment metadata is never used as the conversation title', () {
    const tag =
        '<attached-file path="/local/private/file.pdf" name="file.pdf" />';
    expect(mozeDisplayTitle(tag, chinese: true), '文件附件');
    expect(
        mozeDisplayTitle('<attached-image path="/incomplete', chinese: false),
        'Image attachment');
    expect(mozeDisplayTitle('Read this\n\n$tag', chinese: false), 'Read this');
    expect(mozeDisplayTitle('$tag\n$tag', chinese: true), '2 个附件');
    expect(mozeDisplayTitle('New thread', chinese: true), '新会话');
    expect(mozeDisplayTitle('Meeting notes', chinese: true), 'Meeting notes');
  });
  testWidgets(
      'quick actions reflow at 280 dp with double text and retain tap targets',
      (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(280, 800);
    addTearDown(t.view.reset);
    final seen = <String>[];
    await t.pumpWidget(MaterialApp(
        home: Scaffold(
            body: MediaQuery(
                data: const MediaQueryData(textScaler: TextScaler.linear(2)),
                child: ListView(children: [
                  MozeV070ActionStrip(actions: [
                    for (final title in [
                      'Schedule',
                      'Follow-ups',
                      'Delegation',
                      'Preferences'
                    ])
                      (
                        id: title,
                        icon: Icons.event,
                        label: title,
                        run: () {
                          seen.add(title);
                        }
                      )
                  ]),
                  MozeWorkspacePreview(
                      local: true,
                      unavailable: false,
                      impact: 'Drafts 2',
                      unfinished: 3,
                      pendingShares: 1,
                      onClose: () {
                        seen.add('close');
                      }),
                ])))));
    for (final label in [
      'Schedule',
      'Follow-ups',
      'Delegation',
      'Preferences'
    ]) {
      final button = find.byKey(ValueKey(label));
      await t.ensureVisible(button);
      await t.pumpAndSettle();
      expect(t.getSize(button).height, greaterThanOrEqualTo(48));
      await t.tap(button);
    }
    expect(seen, ['Schedule', 'Follow-ups', 'Delegation', 'Preferences']);
    expect(find.textContaining('Drafts 2'), findsOneWidget);
    expect(t.takeException(), isNull);
  });
}
