import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/main.dart' show FloatingDock, HomeShell;
import 'package:openmausbot_flutter/moze_boards_page.dart';

const frontend = MethodChannel('com.openmausbot.android/frontend');
const board = MethodChannel('com.openmausbot.android/moze-board');

void main() {
  testWidgets('Home shows shared quota and opens reset details',
      (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    MozeGoUsageStore.shared.value.value = {};
    messenger.setMockMethodCallHandler(frontend, (call) async {
      if (call.method == 'getHomeSnapshot') {
        return <String, Object?>{'running': true, 'bots': [], 'threads': []};
      }
      if (call.method == 'getHomeBoardPin') return null;
      return null;
    });
    messenger.setMockMethodCallHandler(board, (call) async {
      if (call.method == 'getUsage') {
        Map<String, Object?> meter(int percent) => {
              'status': 'ok',
              'percent': percent,
              'resetsAt': '2026-12-09T10:00:00Z',
            };
        return <String, Object?>{
          'status': 'ok',
          'checkedAt': 1796724000000,
          'usage': {
            'rolling': meter(18),
            'weekly': meter(37),
            'monthly': meter(64),
          },
        };
      }
      throw PlatformException(code: 'unexpected', message: call.method);
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(frontend, null);
      messenger.setMockMethodCallHandler(board, null);
      MozeGoUsageStore.shared.value.value = {};
    });

    await tester.pumpWidget(MaterialApp(
      home: HomeShell(
        onThemeChanged: (_) {},
        appearanceMode: 'dark',
        language: 'en',
        onLanguageChanged: (_) {},
      ),
    ));
    await tester.pump();
    await tester.pump();
    await tester.tap(find.descendant(
      of: find.byType(FloatingDock),
      matching: find.text('Devices'),
    ));
    await tester.pumpAndSettle();
    expect(find.text('OpenCode Go'), findsOneWidget);
    expect(find.text('18% used'), findsOneWidget);
    await tester.dragUntilVisible(
      find.text('Details'),
      find.byType(Scrollable).first,
      const Offset(0, -150),
    );
    await tester.tap(find.text('Details'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Resets'), findsNWidgets(3));
    expect(find.textContaining('Updated'), findsNWidgets(2));
  });
}
