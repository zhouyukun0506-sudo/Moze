import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/widgets/moze_primitives.dart';

void main() {
  testWidgets(
      'narrow dock displays only selected large label yet all targets remain named',
      (tester) async {
    final selected = ValueNotifier(0);
    addTearDown(selected.dispose);
    await tester.pumpWidget(MaterialApp(
      home: MediaQuery(
        data: const MediaQueryData(
            size: Size(320, 640), textScaler: TextScaler.linear(2)),
        child: Align(
          alignment: Alignment.bottomCenter,
          child: SizedBox(
            width: 320,
            child: ValueListenableBuilder<int>(
              valueListenable: selected,
              builder: (_, index, child) => FloatingDock(
                selectedIndex: index,
                labels: const ['Chats', 'Workspace', 'Activity', 'Devices'],
                icons: const [
                  (Icons.chat_bubble_outline, Icons.chat_bubble),
                  (Icons.work_outline, Icons.work),
                  (Icons.bolt_outlined, Icons.bolt),
                  (Icons.devices_outlined, Icons.devices),
                ],
                onSelected: (value) => selected.value = value,
              ),
            ),
          ),
        ),
      ),
    ));
    expect(find.text('Chats'), findsOneWidget);
    expect(find.text('Workspace'), findsNothing);
    expect(find.bySemanticsLabel('Workspace'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('Workspace'));
    await tester.pumpAndSettle();
    expect(find.text('Workspace'), findsOneWidget);
    expect(find.text('Chats'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
