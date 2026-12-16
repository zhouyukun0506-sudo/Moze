import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/main.dart' show FloatingDock, HomeShell;

void main() {
  testWidgets('cold home and interleaved tab loads keep each tab independent',
      (tester) async {
    const channel = MethodChannel('com.openmausbot.android/frontend');
    final messenger = tester.binding.defaultBinaryMessenger;
    final inbox = Completer<Map<String, Object?>>();
    final tasks = Completer<Map<String, Object?>>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      return switch (call.method) {
        'getHomeSnapshot' => <String, Object?>{'running': true},
        'getSurfaceSnapshot' => (call.arguments as Map)['surface'] == 'inbox'
            ? inbox.future
            : tasks.future,
        _ => null,
      };
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    await tester.pumpWidget(MaterialApp(
      home: HomeShell(
        onThemeChanged: (_) {},
        appearanceMode: 'dark',
        language: 'en',
        onLanguageChanged: (_) {},
      ),
    ));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    Future<void> openWorkspaceSegment(String segment) async {
      final dockSegment = find.descendant(
        of: find.byType(FloatingDock),
        matching: find.text('Workspace'),
      );
      if (dockSegment.evaluate().isNotEmpty &&
          find.text(segment).evaluate().isEmpty) {
        await tester.tap(dockSegment);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
      }
      await tester.tap(find.text(segment));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
    }

    await tester.tap(find.descendant(
      of: find.byType(FloatingDock),
      matching: find.text('Workspace'),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    await openWorkspaceSegment('Inbox');
    await openWorkspaceSegment('Tasks');
    tasks.complete(<String, Object?>{
      'routines': [
        {'id': 'test-task', 'name': 'Enabled test task', 'enabled': true},
      ],
    });
    await tester.pumpAndSettle();
    expect(find.text('Enabled test task'), findsOneWidget);

    inbox.complete(<String, Object?>{});
    await tester.pumpAndSettle();
    expect(find.text('Enabled test task'), findsOneWidget);

    await tester.tap(find.text('Enabled'));
    await tester.pumpAndSettle();
    await openWorkspaceSegment('Inbox');
    expect(find.text('Unread'), findsOneWidget);
    await openWorkspaceSegment('Tasks');
    expect(
      tester
          .widget<SegmentedButton<String>>(
              find.widgetWithText(SegmentedButton<String>, 'Enabled'))
          .selected,
      {'enabled'},
    );
    expect(tester.takeException(), isNull);
  });
}
