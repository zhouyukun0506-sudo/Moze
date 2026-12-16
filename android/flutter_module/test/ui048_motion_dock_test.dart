// Replacement regression based on the historical test topic, not recovered source.
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fl_clash/ui/navigation_dock.dart';

void main() {
  testWidgets('Dock dispatches one selection', (t) async {
    final calls = <int>[];
    await t.pumpWidget(MaterialApp(
        home: Scaffold(
            body: NavigationDock(
                selectedIndex: 0,
                onSelected: calls.add,
                destinations: [
          for (final s in ['Home', 'Tasks', 'More'])
            NavigationDockDestination(
                label: s,
                iconBuilder: (size, color, selected) =>
                    Icon(Icons.home, size: size, color: color))
        ]))));
    await t.tap(find.text('Tasks').first);
    await t.pumpAndSettle();
    expect(calls, [1]);
  });
}
