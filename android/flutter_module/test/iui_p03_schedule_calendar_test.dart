import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/features/v070/action_schedule_700.dart';
import 'package:openmausbot_flutter/features/v070/assistant_store_700.dart';
import 'package:openmausbot_flutter/features/v070/calendar_reconcile_080.dart';
import 'package:openmausbot_flutter/features/v070/intake_merge_080.dart';
import 'package:openmausbot_flutter/features/v070/v070_intake.dart';
import 'package:openmausbot_flutter/features/v070/v070_schedule_view.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  final received = DateTime.utc(2026, 12, 19, 0, 0).millisecondsSinceEpoch;
  const tz = 540;
  const ws = 'local';

  late Map<String, Map<String, Object?>> widgetStore;
  late Map<String, Map<String, Object?>> osEvents;
  late List<String> writeActions;
  late Map<String, Object?> osCalendarConfig;
  var osSeq = 0;

  Map<String, Object?> osRow(String id) => osEvents[id]!;

  setUp(() async {
    widgetStore = {};
    osEvents = {};
    writeActions = [];
    osSeq = 0;
    osCalendarConfig = {
      'id': 'cal1', 'name': '主日历', 'primary': true, 'readOnly': false,
    };
    MozeAssistant700Store.shared.resetForTest();
    MozeV070CalendarService.shared.resetForTest();

    const channel = MethodChannel('com.openmausbot.android/frontend');
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'getWidgetState':
          final key = '${(call.arguments as Map)['key']}';
          return widgetStore[key] ?? <String, Object?>{};
        case 'saveWidgetState':
          final args = call.arguments as Map;
          widgetStore['${args['key']}'] =
              Map<String, Object?>.from(args['state'] as Map);
          return null;
        case 'getActiveWorkspace':
          return {'mode': 'local', 'id': null, 'workspaceEpoch': 1};
        case 'v070CalendarStatus':
          return {
            'platform': 'android',
            'available': true,
            'readGranted': true,
            'writeGranted': true,
          };
        case 'v070ListCalendars':
          return {
            'ok': true,
            'calendars': [osCalendarConfig],
          };
        case 'v070ReadCalendar':
          final args = call.arguments as Map;
          final from = (args['fromMs'] as num).toInt();
          final to = (args['toMs'] as num).toInt();
          final rows = [
            for (final e in osEvents.values)
              if ((e['startAtMs'] as num).toInt() >= from - 7 * 86400000 &&
                  (e['startAtMs'] as num).toInt() <= to + 7 * 86400000)
                e,
          ];
          return {'ok': true, 'readAtMs': DateTime.now().millisecondsSinceEpoch, 'events': rows};
        case 'v070WriteCalendarEvent':
          final args = Map<String, Object?>.from(call.arguments as Map);
          final action = args['action'] as String;
          writeActions.add(action);
          if (action == 'create') {
            final id = 'os-${++osSeq}';
            osEvents[id] = {
              'id': id,
              'eventId': id,
              'calendarId': args['calendarId'] ?? 'cal1',
              'title': args['title'],
              'startAtMs': args['startAtMs'],
              'endAtMs': args['endAtMs'],
              'location': args['location'] ?? '',
              'rrule': args['rrule'] ?? '',
              'availability': 'busy',
            };
            final row = osRow(id);
            return {
              'ok': true,
              'status': 'saved',
              'eventId': id,
              'verified': {
                'ok': true,
                'title': row['title'],
                'startAtMs': row['startAtMs'],
                'endAtMs': row['endAtMs'],
                'location': row['location'],
              },
            };
          }
          if (action == 'update') {
            final id = args['eventId'] as String?;
            if (id == null || !osEvents.containsKey(id)) {
              return {'ok': false, 'status': 'conflict', 'code': 'conflict', 'error': 'missing'};
            }
            if (args['expectedStartAtMs'] != null &&
                osEvents[id]!['startAtMs'] != args['expectedStartAtMs']) {
              return {'ok': false, 'status': 'conflict', 'code': 'conflict', 'error': 'changed outside'};
            }
            final row = osEvents[id]!;
            row['title'] = args['title'];
            row['startAtMs'] = args['startAtMs'];
            row['endAtMs'] = args['endAtMs'];
            row['location'] = args['location'] ?? '';
            return {
              'ok': true,
              'status': 'saved',
              'eventId': id,
              'verified': {
                'ok': true,
                'title': row['title'],
                'startAtMs': row['startAtMs'],
                'endAtMs': row['endAtMs'],
                'location': row['location'],
              },
            };
          }
          if (action == 'delete') {
            final id = args['eventId'] as String?;
            if (id == null || !osEvents.containsKey(id)) {
              return {'ok': false, 'status': 'conflict', 'error': 'missing'};
            }
            osEvents.remove(id);
            return {'ok': true, 'status': 'deleted', 'eventId': id};
          }
          return {'ok': false, 'status': 'bad_action'};
      }
      return null;
    });
    addTearDown(() async {
      messenger.setMockMethodCallHandler(
          const MethodChannel('com.openmausbot.android/frontend'), null);
      MozeAssistant700Store.shared.resetForTest();
      MozeV070CalendarService.shared.resetForTest();
    });
  });

  test('P03 core flow: 16:00, 10m early, 35m travel -> 15:15 depart; 14:00 stays; restart no duplicate local or OS event',
      () async {
    final store = MozeAssistant700Store.shared;
    final text = '周五下午三点去 A 楼开会，提前十分钟到，带最新报价单\n'
        '从家里过去要 35 分钟，没收到供应商的确认就两点提醒我';
    final draft = mozeParseActionDrafts(text,
            workspace: ws, receivedAtMs: received, tzOffsetMinutes: tz)
        .single;
    final edited = mozeApplyActionEdit(draft, '改成四点，地点不变');
    expect(edited.id, draft.id);
    expect(mozeFormatLocalTime(edited.startAtMs!, tz), '16:00');
    final tl = mozeActionTimeline(edited)!;
    expect(mozeFormatLocalTime(tl.departAtMs, tz), '15:15');
    expect(mozeFormatLocalTime(edited.followUpAtMs!, tz), '14:00');
    expect(edited.location, 'A楼');

    await store.addDraft(ws, edited);
    final c1 = await store.confirmDraft(ws, edited, kind: MozeActionKind.schedule);
    expect(c1.ok, isTrue, reason: c1.message);
    final c2 = await store.confirmDraft(ws, edited, kind: MozeActionKind.schedule);
    expect(c2.alreadyConfirmed, isTrue);
    final evId = c1.event!.id;
    expect(store.eventsFor(ws).where((e) => e.title.contains('开会')).length, 1);

    // Restart persistence before first system write.
    store.resetForTest();
    expect(await store.ensureLoaded(ws, force: true), isTrue);
    final ev = store.eventById(ws, evId)!;
    expect(ev.startAtMs, edited.startAtMs);
    final evRemindersBefore = ev.reminders.where((r) => r.fixedClock).toList();
    expect(evRemindersBefore.isNotEmpty, isTrue);
    expect(evRemindersBefore.first.atMs, edited.followUpAtMs);

    final cal = MozeV070CalendarService.shared;
    cal.resetForTest();
    await cal.refresh(workspace: ws);
    final w1 = await cal.writeEventToSystem(ws, ev, calendarId: 'cal1');
    expect(w1['ok'], isTrue, reason: '${w1['error']}');
    expect(w1['status'], 'saved');
    expect(osEvents.length, 1);
    expect(writeActions.where((a) => a == 'create').length, 1);

    final linked = store.eventById(ws, evId)!;
    expect(linked.deviceEventId, isNotNull);
    expect(linked.deviceSyncedStartAtMs, linked.startAtMs);

    // Restart after system write -> deviceEventId restored -> update instead of create.
    store.resetForTest();
    cal.resetForTest();
    await store.ensureLoaded(ws, force: true);
    await cal.refresh(workspace: ws);
    final reloaded = store.eventById(ws, evId)!;
    expect(reloaded.deviceEventId, linked.deviceEventId);
    final w2 = await cal.writeEventToSystem(ws, reloaded, calendarId: 'cal1');
    expect(w2['ok'], isTrue, reason: '${w2['error']}');
    expect(writeActions.where((a) => a == 'create').length, 1);
    expect(writeActions.last, 'update');
    expect(osEvents.length, 1);

    // Locked fixed schedule cannot be rescheduled.
    final locked = MozeScheduleEvent(
      id: 'locked1',
      workspace: ws,
      title: '固定值班',
      startAtMs: edited.startAtMs! + 3 * 3600000,
      endAtMs: edited.startAtMs! + 4 * 3600000,
      kind: MozeScheduleKind.fixed,
      movable: false,
      locked: true,
    );
    await store.upsertEvent(ws, locked);
    expect(
      () => store.rescheduleEvent(ws, 'locked1', edited.startAtMs! + 2 * 3600000),
      throwsA(isA<MozeStoreFailure>().having((e) => e.code, 'code', 'locked')),
    );
  });

  test('external OS reschedule, OS deletion, partial-window guard, recurrence diff and read-only mode across restart',
      () async {
    final store = MozeAssistant700Store.shared;
    final day = DateTime.now().millisecondsSinceEpoch + 2 * 86400000;
    final ev = MozeScheduleEvent(
      id: 'ev-os-test',
      workspace: ws,
      title: '评审会',
      startAtMs: day,
      endAtMs: day + 3600000,
      kind: MozeScheduleKind.fixed,
      movable: true,
      locked: false,
      tzOffsetMinutes: 540,
      deviceEventId: 'os-99',
      deviceCalendarId: 'cal1',
      deviceSyncedTitle: '评审会',
      deviceSyncedStartAtMs: day,
      deviceSyncedEndAtMs: day + 3600000,
      deviceSyncedLocation: '',
    );
    await store.upsertEvent(ws, ev);
    osSeq = 99;
    osEvents['os-99'] = {
      'id': 'os-99', 'eventId': 'os-99', 'calendarId': 'cal1',
      'title': '评审会', 'startAtMs': day, 'endAtMs': day + 3600000,
      'location': '', 'rrule': '', 'availability': 'busy',
    };
    final cal = MozeV070CalendarService.shared;
    cal.resetForTest();
    await cal.refresh(workspace: ws);
    expect(cal.reconcileDiffs, isEmpty);

    // User reschedules directly in system calendar app.
    osEvents['os-99']!['startAtMs'] = day + 1800000;
    osEvents['os-99']!['endAtMs'] = day + 5400000;
    await cal.refresh(workspace: ws);
    expect(cal.reconcileDiffs.length, 1);
    expect(cal.reconcileDiffs.single.kind, MozeCalendarDiffKind.externalUpdated);
    expect(cal.reconcileDiffs.single.fields.first.label, '开始时间');
    // Local store is not silently overwritten.
    expect(store.eventById(ws, 'ev-os-test')!.startAtMs, day);

    // User deletes in system calendar app -> externalDeleted reported.
    osEvents.remove('os-99');
    await cal.refresh(workspace: ws);
    expect(cal.reconcileDiffs.single.kind, MozeCalendarDiffKind.externalDeleted);

    // Unchecked calendar is never reported as deleted.
    await cal.setCalendarSelected('cal1', false);
    // Force another calendar selected or empty set -> selectedCalendarIds lacks cal1.
    await cal.refresh(workspace: ws);
    expect(cal.reconcileDiffs.where((d) => d.kind == MozeCalendarDiffKind.externalDeleted), isEmpty);

    // Recurrence rule + excluded occurrence diff via pure function.
    final rStart = day + 10 * 86400000;
    final localMaster = MozeScheduleEvent(
      id: 'rm', workspace: ws, title: '周会',
      startAtMs: rStart, endAtMs: rStart + 3600000,
      kind: MozeScheduleKind.fixed, movable: true, locked: false,
      rrule: 'FREQ=WEEKLY;COUNT=4', excludedOccurrenceStarts: [rStart + 604800000],
      deviceEventId: 'os-rm', deviceCalendarId: 'cal1',
    );
    final osMaster = MozeScheduleEvent(
      id: 'device:os-rm', workspace: ws, title: '周会',
      startAtMs: rStart, endAtMs: rStart + 3600000,
      kind: MozeScheduleKind.fixed, movable: false, locked: true,
      rrule: 'FREQ=WEEKLY;COUNT=6', deviceEventId: 'os-rm',
      recurrenceSourceId: null,
    );
    final osOcc = MozeScheduleEvent(
      id: 'device:occ1', workspace: ws, title: '周会',
      startAtMs: rStart + 604800000, endAtMs: rStart + 604800000 + 3600000,
      kind: MozeScheduleKind.fixed, movable: false, locked: true,
      deviceEventId: 'os-rm-ex1', recurrenceSourceId: 'device:master:os-rm',
    );
    final recDiffs = computeMozeCalendarReconcileDiffs(
      localEvents: [localMaster],
      deviceEvents: [osMaster, osOcc],
      selectedCalendarIds: {'cal1'},
      fromMs: rStart - 86400000,
      toMs: rStart + 30 * 86400000,
    );
    expect(recDiffs.any((d) => d.kind == MozeCalendarDiffKind.recurrenceExceptionDiff), isTrue);

    // Read-only mode blocks writes and deletes, survives restart, still allows reading.
    osEvents['os-99'] = {
      'id': 'os-99', 'eventId': 'os-99', 'calendarId': 'cal1',
      'title': '评审会', 'startAtMs': day, 'endAtMs': day + 3600000,
      'location': '', 'rrule': '', 'availability': 'busy',
    };
    await cal.setCalendarSelected('cal1', true);
    await cal.setReadOnlyMode(ws, true);
    final actionsBefore = writeActions.length;
    final blockedWrite = await cal.writeEventToSystem(ws, ev, calendarId: 'cal1');
    expect(blockedWrite['ok'], isFalse);
    expect(blockedWrite['status'], 'read_only_mode');
    final blockedDelete = await cal.removeEventFromSystem(ws, ev);
    expect(blockedDelete['status'], 'read_only_mode');
    expect(writeActions.length, actionsBefore);

    store.resetForTest();
    cal.resetForTest();
    await store.ensureLoaded(ws, force: true);
    await cal.refresh(workspace: ws);
    expect(cal.readOnlyMode, isTrue);
    expect(cal.readGranted, isTrue);
    await cal.refresh(workspace: ws); expect(cal.readGranted, isTrue);
    final blockedAfterRestart = await cal.writeEventToSystem(ws, ev, calendarId: 'cal1');
    expect(blockedAfterRestart['status'], 'read_only_mode');
  });

  testWidgets('schedule view exposes read-only toggle and renders reconciliation diff card',
      (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(390, 2000);
    addTearDown(tester.view.reset);
    final store = MozeAssistant700Store.shared;
    final day = DateTime.now().millisecondsSinceEpoch + 86400000;
    await store.upsertEvent(ws, MozeScheduleEvent(
      id: 'ev-ui', workspace: ws, title: '设计评审',
      startAtMs: day, endAtMs: day + 3600000,
      kind: MozeScheduleKind.fixed, movable: true, locked: false,
      deviceEventId: 'os-77', deviceCalendarId: 'cal1',
      deviceSyncedTitle: '设计评审', deviceSyncedStartAtMs: day,
      deviceSyncedEndAtMs: day + 3600000,
    ));
    osSeq = 77;
    osEvents['os-77'] = {
      'id': 'os-77', 'eventId': 'os-77', 'calendarId': 'cal1',
      'title': '设计评审', 'startAtMs': day + 1200000, 'endAtMs': day + 4800000,
      'location': '', 'rrule': '', 'availability': 'busy',
    };
    final cal = MozeV070CalendarService.shared..resetForTest();
    await cal.refresh(workspace: ws);
    expect(cal.reconcileDiffs, isNotEmpty);

    await tester.pumpWidget(MaterialApp(
      locale: const Locale('zh'),
      supportedLocales: const [Locale('en'), Locale('zh')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: const Scaffold(
        body: MozeV070PersonalScheduleView(workspaceScope: ws, embedded: true),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.byKey(const ValueKey('v070-calendar-readonly-chip')), findsOneWidget);
    expect(find.byKey(const ValueKey('v070-calendar-reconcile-diffs')), findsOneWidget);
    expect(find.textContaining('系统日历对账'), findsOneWidget);

    await tester.ensureVisible(find.byKey(const ValueKey('v070-calendar-readonly-chip')));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.byKey(const ValueKey('v070-calendar-readonly-chip')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(cal.readOnlyMode, isTrue);
    expect(store.assistantSettingsFor(ws)['calendarReadOnly'], isTrue);
    expect(tester.takeException(), isNull);
  });

  test('multi-material intake merge suggests candidates with diffs and never overwrites silently', () {
    final base = mozeParseActionDrafts('周五下午三点去 A 楼开会',
            workspace: ws, receivedAtMs: received, tzOffsetMinutes: tz)
        .single;
    final shot = mozeParseActionDrafts('周五下午四点去 B 会议室开会',
            workspace: ws, receivedAtMs: received, tzOffsetMinutes: tz)
        .single
        .copyWith(
      title: base.title,
      materials: [
        const MozeActionMaterial(id: 'm-shot', kind: 'image_ocr', title: '截图', text: '改到四点'),
      ],
    );
    final suggestions = findMozeIntakeMergeSuggestions(incoming: shot, existing: [base]);
    expect(suggestions, isNotEmpty);
    expect(suggestions.first.differences, isNotEmpty);

    // Merge without overwriteFields keeps old time/location, only unions materials.
    final keepOld = applyMozeIntakeMerge(base, shot);
    expect(keepOld.startAtMs, base.startAtMs);
    expect(keepOld.location, base.location);
    expect(keepOld.materials.any((m) => m.id == 'm-shot'), isTrue);

    // Explicit field allowlist overwrites only chosen fields.
    final explicit = applyMozeIntakeMerge(base, shot, overwriteFields: {'location'});
    expect(explicit.location, 'B 会议室');
    expect(explicit.startAtMs, base.startAtMs);
  });
}
