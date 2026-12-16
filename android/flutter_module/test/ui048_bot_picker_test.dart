// Replacement regression based on the historical test topic, not recovered source.
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/widgets/moze_chat_inbox.dart';

void main() {
  testWidgets('Identical assistant names keep their own action targets',
      (t) async {
    var id = '';
    Widget row(String key) => MozeInboxRow(
        text: (e, z) => e,
        data: {'botId': key, 'threadId': key},
        title: 'Assistant',
        subtitle: key,
        activeLabel: null,
        identity: const Icon(Icons.chat),
        onOpen: () async {
          id = key;
        },
        onAction: (a) async {},
        allowArchive: false);
    await t.pumpWidget(MaterialApp(
        home: Scaffold(body: Column(children: [row('Alpha'), row('Beta')]))));
    await t.tap(find.text('Beta'));
    await t.pumpAndSettle();
    expect(id, 'Beta');
  });
}
