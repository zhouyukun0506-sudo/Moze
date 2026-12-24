import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/core/moze_bridge.dart';
import 'package:openmausbot_flutter/features/v070/v070.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final tz = DateTime.now().timeZoneOffset.inMinutes;
  final fixed = DateTime(2026, 12, 19, 9).millisecondsSinceEpoch;

  Future<void> clearIntakes() async {
    final controller = MozeV070IntakeController.shared;
    for (final intake in List<MozeV070Intake>.from(controller.intakes)) {
      await controller.dismiss(intake.eventId);
    }
  }

  setUp(() async {
    await clearIntakes();
    MozeAssistant700Store.shared.resetForTest();
    MozeV070IslandCoordinator.shared.resetForTest();
    MozeV070VoiceService.shared.clearCandidate();
    await MozeV070Native.disposeForTest();
    messenger.setMockMethodCallHandler(mozeFrontendChannel, (call) async {
      switch (call.method) {
        case 'getWidgetState':
          return null;
        case 'v070TakePendingShare':
          return {'events': <Object?>[]};
        case 'v070PickFiles':
          final args = Map<String, Object?>.from(call.arguments as Map);
          if (args['source'] == 'clipboard') {
            return {
              'ok': true,
              'text':
                  '今天下午三点去 A 楼开会，提前十分钟到，带最新报价单\n从家里过去要 35 分钟，没收到供应商的确认就两点提醒我',
              'files': <Object?>[],
            };
          }
          return {'ok': false, 'cancelled': true, 'files': <Object?>[]};
        case 'v070SpeechPermission':
          return {
            'micGranted': true,
            'speechAuthorized': true,
            'speechAvailable': true,
            'onDeviceAvailable': true,
            'requiresNetworkConsent': false,
            'engine': 'test_system_speech',
          };
        case 'v070SpeechStart':
          final args = Map<String, Object?>.from(call.arguments as Map);
          return {
            'ok': true,
            'sessionId': args['sessionId'],
            'engine': 'test_system_speech',
          };
        default:
          return null;
      }
    });
  });

  tearDown(() async {
    await clearIntakes();
    MozeV070IslandCoordinator.shared.resetForTest();
    MozeV070VoiceService.shared.clearCandidate();
    await MozeV070Native.disposeForTest();
    messenger.setMockMethodCallHandler(mozeFrontendChannel, null);
    MozeAssistant700Store.shared.resetForTest();
  });

  Widget app(Widget home) => MaterialApp(
        locale: const Locale('zh'),
        supportedLocales: const [Locale('en'), Locale('zh')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: Scaffold(body: home),
      );

  test(
      'island coordinator keeps one active surface and background arrivals never steal focus',
      () {
    final islands = MozeV070IslandCoordinator.shared..resetForTest();
    islands.register('a');
    islands.register('b');
    expect(islands.request('a'), isTrue);
    expect(islands.activeId, 'a');
    expect(islands.request('b', takeFocus: false), isFalse);
    expect(islands.activeId, 'a');
    islands.toggle('a');
    expect(islands.activeId, isNull);
    expect(islands.request('b', takeFocus: false), isTrue);
    expect(islands.isActive('b'), isTrue);
    islands.unregister('b');
    expect(islands.activeId, isNull);
  });

  testWidgets(
      'island hidden when idle, shows most urgent item and returns focus after open',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 760);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    String? openedId;
    await tester.pumpWidget(app(MozeV070NowIsland(
      workspaceScope: 'local',
      nowMs: fixed,
      onOpenFocus: (item) async => openedId = item.id,
    )));
    await tester.pump();
    expect(find.byKey(const ValueKey('v070-now-island')), findsNothing);

    final store = MozeAssistant700Store.shared;
    final start = DateTime(2026, 12, 19, 15).millisecondsSinceEpoch;
    await store.addEvent(
      'local',
      MozeScheduleEvent(
        id: 'e1',
        workspace: 'local',
        title: '去 A楼开会',
        startAtMs: start,
        endAtMs: start + 3600000,
        earlyArrivalMinutes: 10,
        travelMinutes: 35,
        tzOffsetMinutes: tz,
      ),
    );
    await tester.pump();
    expect(find.byKey(const ValueKey('v070-now-island')), findsOneWidget);
    final expectedDeparture = mozeFormatLocalTime(start - 45 * 60000, tz);
    expect(find.textContaining('$expectedDeparture 出发'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('v070-now-island')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('v070-now-handle')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('v070-now-handle')));
    await tester.pumpAndSettle();
    expect(openedId, isNotNull);
    expect(openedId, isNotEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'shared intake shows evidence and preferences, blocks on conflict, applies an alternative and preserves drafts on cancel',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(412, 900);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final store = MozeAssistant700Store.shared;
    final controller = MozeV070IntakeController.shared;
    controller.setWorkspace('local');
    final intake = await controller.pickIntoIntake(source: 'clipboard');
    expect(intake, isNotNull);
    final draftId = '${intake!.eventId}_0';
    // Pin the busy appointment to the local date carried by this intake so
    // the regression stays deterministic across midnight and timezones.
    final receivedLocal =
        DateTime.fromMillisecondsSinceEpoch(intake.receivedAtMs);
    final busyStart = DateTime(
      receivedLocal.year,
      receivedLocal.month,
      receivedLocal.day,
      14,
    ).millisecondsSinceEpoch;
    await store.addEvent(
      'local',
      MozeScheduleEvent(
        id: 'busy',
        workspace: 'local',
        title: '既有安排',
        startAtMs: busyStart,
        endAtMs: busyStart + 1800000,
        locked: true,
        tzOffsetMinutes: tz,
      ),
    );

    // Preferences: global 10, this event 20 -> resolution uses one-off.
    await store.upsertPreference(
      'local',
      MozePreference(
        id: 'pref_global',
        kind: MozePrefKind.earlyArrival,
        scope: MozePrefScope.global,
        source: MozePrefSource.explicit,
        value: 10,
        createdAtMs: fixed - 1000,
        workspace: 'local',
        label: '会议提前 10 分钟',
        sourceRef: '你的会议偏好',
      ),
    );
    await store.upsertPreference(
      'local',
      MozePreference(
        id: 'pref_once',
        kind: MozePrefKind.earlyArrival,
        scope: MozePrefScope.oneOff,
        source: MozePrefSource.explicit,
        value: 20,
        createdAtMs: fixed,
        workspace: 'local',
        eventId: draftId,
        label: '本次提前 20 分钟',
        sourceRef: '本次例外',
      ),
    );

    await tester.pumpWidget(app(MozeV070IntakeQueue(
      workspaceScope: 'local',
      maxVisible: 2,
    )));
    await tester.pumpAndSettle();
    expect(find.byKey(ValueKey('v070-intake-card-${intake.eventId}')),
        findsOneWidget);
    await tester
        .tap(find.byKey(ValueKey('v070-intake-parse-${intake.eventId}')));
    await tester.pumpAndSettle();

    expect(find.textContaining('A楼'), findsWidgets);
    expect(find.textContaining('最新报价单'), findsWidgets);
    expect(find.byKey(ValueKey('v070-intake-draft-$draftId')), findsOneWidget);
    expect(find.textContaining('提前 20 分钟'), findsWidgets);

    // Evidence toggle shows the original sentence.
    await tester
        .ensureVisible(find.byKey(ValueKey('v070-intake-evidence-$draftId')));
    await tester.tap(find.byKey(ValueKey('v070-intake-evidence-$draftId')));
    await tester.pumpAndSettle();
    expect(find.textContaining('今天下午三点'), findsWidgets);

    // Scheduling hits the travel conflict and does not persist before it is
    // resolved.
    await tester.ensureVisible(
        find.byKey(ValueKey('v070-intake-schedule-${intake.eventId}')));
    await tester
        .tap(find.byKey(ValueKey('v070-intake-schedule-${intake.eventId}')));
    await tester.pumpAndSettle();
    expect(find.byKey(ValueKey('v070-intake-error-${intake.eventId}')),
        findsOneWidget);
    expect(store.eventsFor('local').length, 1,
        reason: 'no write before conflict resolved');

    final alternative = find.byKey(ValueKey('v070-intake-alt-$draftId-0'));
    await tester.ensureVisible(alternative);
    await tester.tap(alternative);
    await tester.pumpAndSettle();
    expect(find.byKey(ValueKey('v070-intake-error-${intake.eventId}')),
        findsNothing);

    await tester.ensureVisible(
        find.byKey(ValueKey('v070-intake-schedule-${intake.eventId}')));
    await tester
        .tap(find.byKey(ValueKey('v070-intake-schedule-${intake.eventId}')));
    await tester.pumpAndSettle();
    expect(store.eventsFor('local').length, 2);
    expect(controller.intakesFor('local'), isEmpty);

    // Cancel another intake without overwriting existing stored drafts.
    final beforeDrafts = store.draftsFor('local').length;
    final second = await controller.pickIntoIntake(source: 'clipboard');
    expect(second, isNotNull);
    await tester.pump();
    expect(find.byKey(ValueKey('v070-intake-card-${second!.eventId}')),
        findsOneWidget);
    await tester
        .tap(find.byKey(ValueKey('v070-intake-parse-${second.eventId}')));
    await tester.pumpAndSettle();
    expect(store.draftsFor('local').length, beforeDrafts);
    await tester.ensureVisible(
        find.byKey(ValueKey('v070-intake-dismiss-${second.eventId}')));
    await tester
        .tap(find.byKey(ValueKey('v070-intake-dismiss-${second.eventId}')));
    await tester.pumpAndSettle();
    expect(store.draftsFor('local').length, beforeDrafts);
    expect(controller.intakesFor('local'), isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'voice correction updates the same unconfirmed candidate without executing it',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(412, 900);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final store = MozeAssistant700Store.shared;
    final voice = MozeV070VoiceService.shared;
    await tester.pumpWidget(app(MozeV070VoicePanel(
      workspaceScope: 'local',
      entryVisible: true,
    )));
    await tester.pump();

    await voice.sendTextCorrection(
      '周五下午三点在 A 楼开会',
      tzOffsetMinutes: tz,
    );
    await tester.pump();
    expect(find.byKey(const ValueKey('v070-voice-draft')), findsOneWidget);
    final before = voice.snapshot.draft!;

    await voice.sendTextCorrection(
      '改成四点，地点不变',
      tzOffsetMinutes: tz,
    );
    await tester.pump();
    final draft = voice.snapshot.draft!;
    expect(draft.id, before.id);
    expect(draft.confirmed, isFalse, reason: 'voice only produces a candidate');
    expect(draft.location, 'A楼');
    expect(mozeFormatLocalTime(draft.startAtMs!, tz), '16:00');
    expect(store.eventsFor('local'), isEmpty);
    expect(store.todosFor('local'), isEmpty);
    expect(find.textContaining('16:00'), findsWidgets);

    await tester.ensureVisible(find.byKey(const ValueKey('v070-voice-stop')));
    await tester.tap(find.byKey(const ValueKey('v070-voice-stop')));
    await tester.pumpAndSettle();
    expect(voice.active, isFalse);
    expect(tester.takeException(), isNull);
  });
}
