import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/core/moze_bridge.dart';
import 'package:openmausbot_flutter/features/v070/v070.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() {
    MozeAssistant700Store.shared.resetForTest();
    MozeV070IslandCoordinator.shared.resetForTest();
    messenger.setMockMethodCallHandler(mozeFrontendChannel, (call) async {
      switch (call.method) {
        case 'getWidgetState':
          return null;
        case 'saveWidgetState':
          return null;
        case 'mozeWorkbench':
          return {
            'tasks': <Object?>[],
            'bots': [
              {
                'id': 'bot-1',
                'name': '写作助手',
                'projects': [
                  {'id': 'proj-1', 'name': '季度报告'},
                ],
              },
            ],
          };
      }
      return null;
    });
  });

  tearDown(() {
    MozeAssistant700Store.shared.resetForTest();
    MozeV070IslandCoordinator.shared.resetForTest();
    messenger.setMockMethodCallHandler(mozeFrontendChannel, null);
  });

  testWidgets(
      'preference editor uses real project and item selectors instead of fixed ID prompts',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(412, 900);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final store = MozeAssistant700Store.shared;
    await store.ensureLoaded('local');
    final eventId = 'ev_selected_meeting';
    await store.addEvent(
      'local',
      MozeScheduleEvent(
        id: eventId,
        workspace: 'local',
        title: '供应商会议',
        startAtMs: DateTime(2026, 12, 20, 15).millisecondsSinceEpoch,
        endAtMs: DateTime(2026, 12, 20, 16).millisecondsSinceEpoch,
        tzOffsetMinutes: DateTime.now().timeZoneOffset.inMinutes,
      ),
    );

    await tester.pumpWidget(MaterialApp(
      locale: const Locale('zh'),
      supportedLocales: const [Locale('en'), Locale('zh')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: const MozeV070PreferencesPage(workspaceScope: 'local'),
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('v070-pref-add')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('v070-pref-scope')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('项目').last);
    await tester.pumpAndSettle();
    expect(
        find.byKey(const ValueKey('v070-pref-project-picker')), findsOneWidget);
    expect(find.textContaining('项目 ID'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('v070-pref-project-picker')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('写作助手 · 季度报告').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('v070-pref-save')));
    await tester.pumpAndSettle();

    final projectPref = store.prefsFor('local').single;
    expect(projectPref.projectId, 'proj-1');
    expect(projectPref.sourceRef, contains('写作助手 · 季度报告'));

    await tester.tap(find.byKey(const ValueKey('v070-pref-add')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('v070-pref-scope')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('仅本次').last);
    await tester.pumpAndSettle();
    expect(
        find.byKey(const ValueKey('v070-pref-event-picker')), findsOneWidget);
    expect(find.textContaining('事项 ID'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('v070-pref-event-picker')));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('供应商会议').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('v070-pref-save')));
    await tester.pumpAndSettle();

    final oneOff =
        store.prefsFor('local').where((p) => p.id != projectPref.id).single;
    expect(oneOff.eventId, eventId);
    expect(oneOff.sourceRef, contains('供应商会议'));
    expect(tester.takeException(), isNull);
  });
}
