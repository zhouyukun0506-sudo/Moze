import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/main.dart' show FloatingDock, HomeShell;
import 'package:openmausbot_flutter/moze_layout.dart';
import 'package:openmausbot_flutter/widgets/moze_chat_inbox.dart' show MozeInboxList;

const frontend = MethodChannel('com.openmausbot.android/frontend');

void main() {
  testWidgets('offline selected Mac stays selected and Devices stays a tab',
      (tester) async {
    final calls = <String>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(frontend, (call) async {
      calls.add(call.method);
      if (call.method == 'getHomeSnapshot') {
        return {
          'activeWorkspace': {'mode': 'mac', 'id': 'a'},
          'bots': [], 'threads': [], 'error': 'Offline',
        };
      }
      if (call.method == 'getComputerConnections') {
        return [
          {'id': 'b', 'label': 'Study', 'online': true},
          {'id': 'a', 'label': 'Office', 'online': false},
        ];
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(frontend, null));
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
    expect(find.text('Office offline'), findsOneWidget);
    final status = find.byKey(const ValueKey('selected-computer-status'));
    expect(tester.widget<Icon>(status).icon, Icons.wifi_off);
    final dock = find.byType(FloatingDock);
    await tester.tap(find.descendant(of: dock, matching: find.text('Devices')));
    await tester.pumpAndSettle();
    expect(find.text('Paired computers'), findsOneWidget);
    expect(calls, isNot(contains('setActiveWorkspace')));
    expect(calls, isNot(contains('startDesktopVideo')));
    expect(calls, isNot(contains('getComputerDesktopInfo')));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Home applies saved section ordering and visibility',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1024, 768);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final messenger = tester.binding.defaultBinaryMessenger;
    final config = MozeLayoutConfig.defaults();
    final home = config.pages['home']!;
    final bots = home.firstWhere((row) => row['id'] == 'bots');
    final usage = home.firstWhere((row) => row['id'] == 'usage');
    home.remove(bots);
    home.insert(0, bots);
    usage['visible'] = false;
    MozeLayoutStore.shared
      ..loaded = true
      ..config = config;
    messenger.setMockMethodCallHandler(frontend, (call) async {
      if (call.method == 'getHomeSnapshot') {
        return <String, Object?>{'running': true, 'bots': [], 'threads': []};
      }
      if (call.method == 'getHomeBoardPin') return null;
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(frontend, null);
      MozeLayoutStore.shared
        ..loaded = false
        ..config = MozeLayoutConfig.defaults();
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
    expect(find.text('OpenCode Go'), findsNothing);
    expect(
      tester.getTopLeft(find.text('Bots')).dy,
      lessThan(tester.getTopLeft(find.text('This device · Running')).dy),
    );
  });

  testWidgets('Home stays usable on a narrow large-text viewport with keyboard',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 720);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final messenger = tester.binding.defaultBinaryMessenger;
    MozeLayoutStore.shared
      ..loaded = true
      ..config = MozeLayoutConfig.defaults();
    messenger.setMockMethodCallHandler(frontend, (call) async {
      if (call.method == 'getHomeSnapshot') {
        return <String, Object?>{'running': true, 'bots': [], 'threads': []};
      }
      if (call.method == 'getHomeBoardPin') return null;
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(frontend, null);
      MozeLayoutStore.shared.loaded = false;
    });
    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: const TextScaler.linear(1.5),
          viewInsets: const EdgeInsets.only(bottom: 280),
        ),
        child: child!,
      ),
      home: HomeShell(
        onThemeChanged: (_) {},
        appearanceMode: 'dark',
        language: 'en',
        onLanguageChanged: (_) {},
      ),
    ));
    await tester.pump();
    expect(find.byKey(const ValueKey('workspace-switcher')), findsOneWidget);
    expect(find.byType(FloatingDock), findsNothing);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: const TextScaler.linear(1.5),
          viewInsets: EdgeInsets.zero,
        ),
        child: child!,
      ),
      home: HomeShell(
        onThemeChanged: (_) {},
        appearanceMode: 'dark',
        language: 'en',
        onLanguageChanged: (_) {},
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.byType(FloatingDock), findsOneWidget);
    await tester.tap(find.descendant(
      of: find.byType(FloatingDock),
      // At large text the unselected icon keeps its full accessibility label.
      matching: find.bySemanticsLabel('Devices'),
    ));
    await tester.pumpAndSettle();
    await tester.dragUntilVisible(
      find.text('OpenCode Go'),
      find.byType(Scrollable).first,
      const Offset(0, -150),
    );
    expect(find.text('OpenCode Go'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('AppBar page edit stays reachable when Home components are hidden',
      (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    final config = MozeLayoutConfig.defaults();
    for (final row in config.pages['home']!) {
      row['visible'] = false;
    }
    MozeLayoutStore.shared
      ..loaded = true
      ..config = config;
    messenger.setMockMethodCallHandler(frontend, (call) async {
      if (call.method == 'getHomeSnapshot') {
        return <String, Object?>{'running': true, 'bots': [], 'threads': []};
      }
      if (call.method == 'getHomeBoardPin') return null;
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(frontend, null);
      MozeLayoutStore.shared
        ..loaded = false
        ..config = MozeLayoutConfig.defaults();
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
    await tester.pump(const Duration(milliseconds: 50));

    await tester.tap(find.descendant(
      of: find.byType(FloatingDock),
      matching: find.text('Devices'),
    ));
    await tester.pumpAndSettle();

    final editFinder = find.byKey(const ValueKey('home-edit-layout'));
    await tester.dragUntilVisible(
      editFinder,
      find.byType(Scrollable).first,
      const Offset(0, -200),
    );
    // ensureVisible queues the final scroll layout; activate the row
    // after that frame, the same as someone scrolling and then tapping.
    await tester.pumpAndSettle();
    expect(editFinder, findsOneWidget);
    expect(editFinder.hitTestable(), findsOneWidget);
    await tester.tap(editFinder);
    await tester.pumpAndSettle();
    expect(find.byType(MozeLayoutEditorPage), findsOneWidget);
  });


  testWidgets('the Home app bar keeps the layout editor reachable when empty',
      (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    final config = MozeLayoutConfig.defaults();
    for (final row in config.pages['home']!) {
      row['visible'] = false;
    }
    MozeLayoutStore.shared
      ..loaded = true
      ..config = config;
    messenger.setMockMethodCallHandler(frontend, (call) async {
      if (call.method == 'getHomeSnapshot') {
        return <String, Object?>{'running': true, 'bots': [], 'threads': []};
      }
      if (call.method == 'getHomeBoardPin') return null;
      if (call.method == 'getMozeLayoutConfig') {
        return <String, Object?>{'config': config.toJson(), 'history': []};
      }
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(frontend, null);
      MozeLayoutStore.shared
        ..loaded = false
        ..config = MozeLayoutConfig.defaults();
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

    final editFinder = find.byKey(const ValueKey('home-edit-layout'));
    await tester.dragUntilVisible(
      editFinder,
      find.byType(Scrollable).first,
      const Offset(0, -200),
    );
    // ensureVisible queues the final scroll layout; activate the row
    // after that frame, the same as someone scrolling and then tapping.
    await tester.pumpAndSettle();
    expect(editFinder, findsOneWidget);
    expect(editFinder.hitTestable(), findsOneWidget);
    await tester.tap(editFinder);
    await tester.pumpAndSettle();
    expect(find.text('Edit Home page'), findsOneWidget);
    expect(find.text('Reset page'), findsOneWidget);
    expect(find.text('Global defaults'), findsOneWidget);
  });

  testWidgets('mobile Chats tab filters vertical bot list live and supports Bots chip',
      (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    MozeLayoutStore.shared
      ..loaded = true
      ..config = MozeLayoutConfig.defaults();
    messenger.setMockMethodCallHandler(frontend, (call) async {
      if (call.method == 'getHomeSnapshot') {
        return <String, Object?>{
          'running': true,
          'bots': [
            {'id': 'b1', 'name': 'Alpha Helper', 'subtitle': 'Ready', 'working': false},
            {'id': 'b2', 'name': 'Beta Researcher', 'subtitle': 'Running task', 'working': true},
            {'id': 'b3', 'name': 'Gamma Writer', 'subtitle': 'Ready', 'working': false},
            {'id': 'b4', 'name': 'Delta Coder', 'subtitle': 'Ready', 'working': false},
            {'id': 'b5', 'name': 'Epsilon Planner', 'subtitle': 'Ready', 'working': false},
            {'id': 'b6', 'name': 'Zeta Analyst', 'subtitle': 'Ready', 'working': false},
            {'id': 'b7', 'name': 'Eta Tester', 'subtitle': 'Ready', 'working': false},
          ],
          'threads': [
            {'threadId': 't1', 'botId': 'b4', 'botName': 'Delta Coder', 'title': 'Fix build'},
          ],
        };
      }
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(frontend, null);
      MozeLayoutStore.shared.loaded = false;
    });

    await tester.pumpWidget(MaterialApp(
      home: HomeShell(
        onThemeChanged: (_) {},
        appearanceMode: 'dark',
        language: 'en',
        onLanguageChanged: (_) {},
      ),
    ));
    await tester.pumpAndSettle();

    // Working bot ('b2') and recent-thread bot ('b4') appear vertically sorted at top.
    expect(tester.getTopLeft(find.byKey(const ValueKey('bot-tile-b2'))).dy,
        lessThan(tester.getTopLeft(find.byKey(const ValueKey('bot-tile-b1'))).dy));
    expect(tester.getTopLeft(find.byKey(const ValueKey('bot-tile-b4'))).dy,
        lessThan(tester.getTopLeft(find.byKey(const ValueKey('bot-tile-b1'))).dy));

    // Type query to find 'Eta Tester' immediately even if beyond collapsed 6-bot limit.
    await tester.enterText(
        find.byKey(const ValueKey('mobile-chats-search')), 'Eta');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('bot-tile-b7')), findsOneWidget);
    expect(find.byKey(const ValueKey('bot-tile-b1')), findsNothing);

    // Clear search and tap Bots chip to show all bots vertically.
    await tester.enterText(
        find.byKey(const ValueKey('mobile-chats-search')), '');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('mobile-filter-bots')));
    await tester.pumpAndSettle();
    // The seventh bot is below the fold in the virtualized list. Scroll the
    // inbox itself, not the horizontal filter strip or a sibling page.
    await tester.drag(
      find.descendant(of: find.byType(MozeInboxList), matching: find.byType(CustomScrollView)),
      const Offset(0, -300),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('bot-tile-b7')), findsOneWidget);
    expect(find.text('Recent conversations'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
