import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:openmausbot_flutter/core/moze_bridge.dart';
import 'package:openmausbot_flutter/features/v070/v070.dart';
import 'package:openmausbot_flutter/workspace_scope.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  group('F1 shared content -> editable action draft', () {
    final received = DateTime.utc(2026, 12, 19, 0, 0)
        .millisecondsSinceEpoch; // Sat 09:00 JST; the next 周五 is 2026-12-25
    const tz = 540;
    test(
        'sample notice parses concrete date, place, early arrival, travel, conditional reminder and evidence',
        () {
      final text = '周五下午三点去 A 楼开会，提前十分钟到，带最新报价单\n'
          '从家里过去要 35 分钟，先把 Mac 上最新版带到手机，没收到供应商的确认就两点提醒我。不要替我发消息';
      final drafts = mozeParseActionDrafts(text,
          workspace: 'local', receivedAtMs: received, tzOffsetMinutes: tz);
      expect(drafts.length, 1);
      final d = drafts.single;
      // 15:00 JST on Friday 2026-12-25 = 06:00 UTC.
      expect(d.startAtMs, DateTime.utc(2026, 12, 25, 6).millisecondsSinceEpoch);
      expect(d.endAtMs, DateTime.utc(2026, 12, 25, 7).millisecondsSinceEpoch);
      expect(d.location, 'A楼');
      expect(d.earlyArrivalMinutes, 10);
      expect(d.travelMinutes, 35);
      expect(d.bringItems, ['最新报价单']);
      expect(d.counterpart, '供应商');
      expect(d.followUpCondition, contains('未收到供应商的确认'));
      expect(d.followUpAtMs,
          DateTime.utc(2026, 12, 25, 5).millisecondsSinceEpoch); // 14:00 JST
      expect(d.forbidAutoSend, isTrue);
      expect(d.needsConfirm, isFalse);
      expect(d.evidence['location']?.quote, 'A楼');
      expect(d.evidence['time']?.quote, contains('三点'));
      final tl = mozeActionTimeline(d)!;
      expect(tl.arriveAtMs, d.startAtMs! - 10 * 60000);
      expect(tl.departAtMs, d.startAtMs! - 45 * 60000);
      // 14:15 JST = 05:15 UTC.
      expect(tl.departAtMs,
          DateTime.utc(2026, 12, 25, 5, 15).millisecondsSinceEpoch);
    });

    test(
        'multiple items split for individual selection; cross-midnight and next week resolved',
        () {
      final drafts = mozeParseActionDrafts('明天上午10点开会；后天下午2点交报告',
          workspace: 'local', receivedAtMs: received, tzOffsetMinutes: tz);
      expect(drafts.length, 2);
      expect(mozeFormatLocalTime(drafts[0].startAtMs!, tz), '10:00');
      expect(mozeFormatLocalTime(drafts[1].startAtMs!, tz), '14:00');
      final night = mozeParseActionDraftSegment('周五晚上11点到1点值班',
          workspace: 'local', receivedAtMs: received, tzOffsetMinutes: tz)!;
      expect(mozeFormatLocalTime(night.startAtMs!, tz), '23:00');
      expect(mozeFormatLocalTime(night.endAtMs!, tz), '01:00');
      expect(night.endAtMs! - night.startAtMs!, 2 * 3600000);
    });

    test(
        'voice edit changes the same draft: 15->16, depart 14:15->15:15, fixed follow-up 14:00 unchanged',
        () {
      final text = '周五下午三点去 A 楼开会，提前十分钟到，带最新报价单\n'
          '从家里过去要 35 分钟，没收到供应商的确认就两点提醒我';
      final d = mozeParseActionDrafts(text,
              workspace: 'local', receivedAtMs: received, tzOffsetMinutes: tz)
          .single;
      final edited = mozeApplyActionEdit(d, '改成四点，地点不变');
      expect(edited.id, d.id);
      expect(mozeFormatLocalTime(edited.startAtMs!, tz), '16:00');
      expect(mozeFormatLocalTime(edited.endAtMs!, tz), '17:00');
      expect(edited.location, 'A楼');
      expect(edited.bringItems, d.bringItems);
      final tl = mozeActionTimeline(edited)!;
      expect(mozeFormatLocalTime(tl.departAtMs, tz), '15:15');
      expect(mozeFormatLocalTime(edited.followUpAtMs!, tz), '14:00');
      final changes = mozeDescribeActionEdit(d, edited, tz);
      expect(
          changes.any((c) =>
              c.label == '开会' && c.before == '15:00' && c.after == '16:00'),
          isTrue);
      expect(
          changes.any((c) =>
              c.label == '出发' && c.before == '14:15' && c.after == '15:15'),
          isTrue);
      expect(changes.any((c) => c.label == '跟进' && c.unchanged), isTrue);
    });

    test(
        'repeated share event dedupes by event identity while deliberate second item is allowed',
        () async {
      final saved = <String, Object?>{};
      messenger.setMockMethodCallHandler(mozeFrontendChannel, (call) async {
        if (call.method == 'getWidgetState') return null;
        if (call.method == 'saveWidgetState') {
          final a = Map<String, Object?>.from(call.arguments as Map);
          saved['${a['key']}'] = a['state'];
          return null;
        }
        return null;
      });
      addTearDown(
          () => messenger.setMockMethodCallHandler(mozeFrontendChannel, null));
      final store = MozeAssistant700Store.shared..resetForTest();
      final a = mozeParseActionDrafts('明天上午10点开会',
              workspace: 'local',
              receivedAtMs: received,
              tzOffsetMinutes: tz,
              sourceEventId: 'evt_1')
          .first;
      await store.addDraft('local', a);
      final dup = await store.addDraft(
          'local',
          mozeParseActionDrafts('明天上午10点开会',
                  workspace: 'local',
                  receivedAtMs: received,
                  tzOffsetMinutes: tz,
                  sourceEventId: 'evt_1')
              .first);
      expect(dup.id, a.id);
      expect(store.draftsFor('local').length, 1);
      await store.addDraft(
          'local',
          mozeParseActionDrafts('明天上午10点开会',
                  workspace: 'local',
                  receivedAtMs: received,
                  tzOffsetMinutes: tz,
                  sourceEventId: 'evt_2')
              .first);
      expect(store.draftsFor('local').length, 2);
      await store.flush('local');
      expect(saved[MozeAssistant700Store.storageKey('local')], isNotNull);
      store.resetForTest();
    });
  });

  group('F2 personal schedule, conflicts, alternatives, ICS', () {
    const tz = 540;
    int jst(int day, int h, int m) =>
        DateTime.utc(2026, 12, day, h, m).millisecondsSinceEpoch - tz * 60000;
    test(
        'travel overlaps 14:00-14:30 meeting even though meetings do not overlap',
        () {
      final existing = MozeScheduleEvent(
          id: 'ext',
          workspace: 'local',
          title: '已有日程',
          startAtMs: jst(19, 14, 0),
          endAtMs: jst(19, 14, 30),
          locked: true);
      final meeting = MozeScheduleEvent(
        id: 'meet',
        workspace: 'local',
        title: '去 A楼开会',
        startAtMs: jst(19, 15, 0),
        endAtMs: jst(19, 16, 0),
        earlyArrivalMinutes: 10,
        travelMinutes: 35,
        locked: true,
        tzOffsetMinutes: tz,
        reminders: [
          MozeScheduleReminder(
              id: 'depart',
              atMs: 0,
              kind: 'depart',
              label: '出发',
              fixedClock: false),
          MozeScheduleReminder(
              id: 'follow',
              atMs: 0,
              kind: 'followup',
              label: '跟进',
              fixedClock: true),
        ],
      );
      final conflicts = mozeDetectScheduleConflicts(meeting, [existing]);
      expect(conflicts.length, 1);
      expect(conflicts.single.kind, 'travel');
      expect(conflicts.single.blockerId, 'ext');
      final plan = mozePlanReschedule(
          event: meeting, newStartAtMs: jst(19, 16, 0), others: [existing]);
      expect(plan.newEvent.startAtMs, jst(19, 16, 0));
      expect(plan.oldDepartMs, jst(19, 14, 15));
      expect(plan.newDepartMs, jst(19, 15, 15));
      expect(plan.remainingConflicts, isEmpty);
      // Fixed-clock follow-up stays 14:00; departure reminder moves with event.
      expect(plan.unchangedReminders.single.kind, 'followup');
      expect(plan.changedReminders.single.kind, 'depart');
      expect(plan.newEvent.endAtMs, jst(19, 17, 0));
    });

    test(
        '45 minute report before 18:00 finds two concrete non-conflicting slots and reports blockers',
        () {
      final busy = [
        MozeScheduleEvent(
            id: 'b1',
            workspace: 'local',
            title: 'm1',
            startAtMs: jst(20, 9, 0),
            endAtMs: jst(20, 10, 0),
            locked: true),
        MozeScheduleEvent(
            id: 'b2',
            workspace: 'local',
            title: 'm2',
            startAtMs: jst(20, 14, 0),
            endAtMs: jst(20, 15, 0),
            locked: true),
      ];
      final task = MozeScheduleEvent(
          id: 't',
          workspace: 'local',
          title: '修报告',
          startAtMs: jst(20, 16, 0),
          endAtMs: jst(20, 16, 45),
          kind: MozeScheduleKind.focus,
          movable: true);
      final res = mozeFindAlternativeSlots(
        event: task.copyWith(startAtMs: jst(20, 0, 0), endAtMs: jst(20, 0, 45)),
        others: busy,
        windowStartMs: jst(20, 9, 0),
        windowEndMs: jst(20, 18, 0),
      );
      expect(res.options.length, 2);
      for (final o in res.options) {
        expect(o.startAtMs, greaterThanOrEqualTo(jst(20, 9, 0)));
        expect(o.endAtMs, lessThanOrEqualTo(jst(20, 18, 0)));
        for (final b in busy) {
          expect(o.startAtMs < b.endAtMs && b.startAtMs < o.endAtMs, isFalse);
        }
      }
      final full = mozeFindAlternativeSlots(
        event: task.copyWith(startAtMs: jst(20, 9, 0), endAtMs: jst(20, 9, 45)),
        others: [
          MozeScheduleEvent(
              id: 'all',
              workspace: 'local',
              title: '全天',
              startAtMs: jst(20, 8, 0),
              endAtMs: jst(20, 19, 0),
              locked: true),
          MozeScheduleEvent(
              id: 'mv',
              workspace: 'local',
              title: '可移动',
              startAtMs: jst(20, 10, 0),
              endAtMs: jst(20, 11, 0),
              movable: true),
        ],
        windowStartMs: jst(20, 9, 0),
        windowEndMs: jst(20, 18, 0),
      );
      expect(full.options, isEmpty);
      expect(full.conflicts.any((c) => c.contains('可调整') && c.contains('mv')),
          isTrue);
    });

    test('ICS import parses VEVENT and dedupes repeated identical import', () {
      const ics =
          'BEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\nUID:evt-1\r\nDTSTART:20261219T060000Z\r\nDTEND:20261219T063000Z\r\nSUMMARY:Meeting A\\, room\r\nLOCATION:A楼\r\nEND:VEVENT\r\nEND:VCALENDAR';
      final a = mozeParseIcs(ics, workspace: 'local', tzOffsetMinutes: tz);
      final b = mozeParseIcs(ics, workspace: 'local', tzOffsetMinutes: tz);
      expect(a.length, 1);
      expect(a.single.uid, 'evt-1');
      expect(a.single.title, 'Meeting A, room');
      expect(a.single.startAtMs,
          DateTime.utc(2026, 12, 19, 6).millisecondsSinceEpoch);
      final combined = [...a, ...b].map((e) => e.id).toSet();
      expect(combined.length, 1);
    });
  });

  group('F2 device calendar payloads', () {
    test('decodes Android JSON strings and native lists without empty fallback',
        () {
      final calendars = mozeParseCalendarInfos(jsonEncode([
        {
          'id': '42',
          'name': '主日历',
          'account': 'personal@example.test',
          'color': 0xff3366cc,
          'readOnly': false,
          'primary': true,
        }
      ]));
      expect(calendars.single.id, '42');
      expect(calendars.single.primary, isTrue);

      final events = mozeParseDeviceCalendarEvents(
        jsonEncode([
          {
            'id': 'cal_42_7_1766116800000',
            'eventId': '7',
            'calendarId': '42',
            'title': '报价评审',
            'startAtMs': 1766116800000,
            'endAtMs': 1766118600000,
            'allDay': false,
            'availability': 'busy',
            'location': 'A 楼',
            'rrule': 'FREQ=WEEKLY;COUNT=2',
          }
        ]),
        workspace: 'local',
        tzOffsetMinutes: 540,
      );
      expect(events.single.id, 'device:cal_42_7_1766116800000');
      expect(events.single.title, '报价评审');
      expect(events.single.locked, isTrue);
      expect(events.single.deviceSyncedTitle, '报价评审');

      expect(
          mozeParseCalendarInfos([
            {
              'id': 'mac-1',
              'name': 'Work',
              'account': 'work@example.test',
              'primary': true,
            }
          ]).single.id,
          'mac-1');
      expect(() => mozeParseCalendarInfos('{not-json'), throwsFormatException);
      expect(
          () => mozeParseDeviceCalendarEvents(
                '[{"startAtMs":"bad","endAtMs":1}]',
                workspace: 'local',
                tzOffsetMinutes: 0,
              ),
          throwsFormatException);
    });

    test('service loads Android string payload and clears revoke cache',
        () async {
      var revoked = false;
      final readCalls = <Map<String, Object?>>[];
      messenger.setMockMethodCallHandler(mozeFrontendChannel, (call) async {
        switch (call.method) {
          case 'v070CalendarStatus':
            return {
              'platform': 'android',
              'available': true,
              'readGranted': !revoked,
              'writeGranted': !revoked,
            };
          case 'v070ListCalendars':
            return {
              'ok': true,
              'calendars': jsonEncode([
                {
                  'id': '42',
                  'name': '主日历',
                  'account': 'personal@example.test',
                  'primary': true,
                  'readOnly': false,
                }
              ]),
            };
          case 'v070ReadCalendar':
            readCalls.add(
                Map<String, Object?>.from(call.arguments as Map? ?? const {}));
            return {
              'ok': true,
              'events': jsonEncode([
                {
                  'id': 'cal_42_7',
                  'eventId': '7',
                  'calendarId': '42',
                  'title': '报价评审',
                  'startAtMs': 1766116800000,
                  'endAtMs': 1766118600000,
                  'availability': 'busy',
                  'location': 'A 楼',
                }
              ]),
              'readAtMs': 1766116700000,
            };
        }
        return null;
      });
      addTearDown(() async {
        messenger.setMockMethodCallHandler(mozeFrontendChannel, null);
        MozeAssistant700Store.shared.resetForTest();
        MozeV070CalendarService.shared.resetForTest();
      });
      MozeAssistant700Store.shared.resetForTest();
      final service = MozeV070CalendarService.shared..resetForTest();

      await service.refresh(workspace: 'cal_ws');
      expect(service.calendars.single.name, '主日历');
      expect(service.selectedCalendarIds, {'42'});
      expect(service.deviceEvents.single.title, '报价评审');
      expect(
          MozeAssistant700Store.shared.deviceEventsFor('cal_ws').single.title,
          '报价评审');
      expect(readCalls.single['calendarIds'], ['42']);

      await service.setCalendarSelected('42', false);
      expect(service.selectedCalendarIds, isEmpty);
      expect(readCalls, hasLength(1),
          reason: 'deselecting every calendar must not fall back to all');
      expect(service.deviceEvents, isEmpty);
      expect(MozeAssistant700Store.shared.deviceEventsFor('cal_ws'), isEmpty);
      expect(service.error, contains('未选择'));

      revoked = true;
      await service.refresh(workspace: 'cal_ws');
      expect(service.readGranted, isFalse);
      expect(service.error, contains('未授权'));
      expect(service.calendars, isEmpty);
      expect(service.selectedCalendarIds, isEmpty);
      expect(service.deviceEvents, isEmpty);
      expect(MozeAssistant700Store.shared.deviceEventsFor('cal_ws'), isEmpty);
    });
  });

  group('F4 follow-up evidence', () {
    final now = DateTime.utc(2026, 12, 19, 2).millisecondsSinceEpoch;
    MozeFollowUpCase makeCase({bool legacy = false}) => MozeFollowUpCase(
          id: 'c1',
          workspace: 'local',
          category: MozeFollowUpCategory.waitingThem,
          title: '等供应商确认',
          deliverable: '最新报价单确认',
          dueAtMs: now + 3600000,
          createdAtMs: now - 1000,
          counterpartName: '供应商',
          counterpartAccountId: 'acct_vendor',
          counterpartThreadId: 'thread_vendor',
          sourceThreadId: 'chat_1',
          sourceMessageId: 'm1',
          evidenceKind: 'external_confirmation',
          allowedAccounts: const ['acct_vendor'],
          allowedThreadIds: const ['thread_vendor'],
          legacyCancelIfReplied: legacy,
          status: MozeFollowUpStatus.active,
        );
    MozeEvidenceEvent ev(String id, String kind,
            {String? account,
            String? thread,
            String? sender,
            String? senderAddress,
            bool assistant = false,
            bool auto = false,
            bool cc = false,
            String text = '',
            bool revoked = false,
            bool offline = false,
            String? file,
            String? digest}) =>
        MozeEvidenceEvent(
            id: id,
            kind: kind,
            atMs: now,
            workspace: 'local',
            accountId: account,
            threadId: thread,
            senderName: sender,
            senderAddress: senderAddress,
            fromAssistant: assistant,
            autoReply: auto,
            isCc: cc,
            text: text,
            revoked: revoked,
            offline: offline,
            deliverableName: file,
            fileDigest: digest);

    test(
        'assistant reply / wrong thread / same name / cc / auto reply never fulfill; only bound source confirmation does',
        () {
      final c = makeCase();
      expect(
          mozeEvaluateFollowUpCase(c, [
            ev('a', 'chat_message', thread: 'chat_1', assistant: true)
          ]).status,
          isNot(MozeFollowUpStatus.fulfilled));
      expect(
          mozeEvaluateFollowUpCase(c, [
            ev('b', 'email',
                account: 'acct_vendor', thread: 'other', text: '已确认')
          ]).status,
          isNot(MozeFollowUpStatus.fulfilled));
      expect(
          mozeEvaluateFollowUpCase(c, [
            ev('c', 'email',
                account: 'other_acct', thread: 'thread_vendor', text: '已确认')
          ]).status,
          isNot(MozeFollowUpStatus.fulfilled));
      expect(
          mozeEvaluateFollowUpCase(c, [
            ev('d', 'email',
                account: 'acct_vendor',
                thread: 'thread_vendor',
                auto: true,
                text: '自动回复')
          ]).status,
          isNot(MozeFollowUpStatus.fulfilled));
      expect(
          mozeEvaluateFollowUpCase(c, [
            ev('e', 'email',
                account: 'acct_vendor',
                thread: 'thread_vendor',
                cc: true,
                text: '已确认')
          ]).status,
          isNot(MozeFollowUpStatus.fulfilled));
      final defer = mozeEvaluateFollowUpCase(c, [
        ev('f', 'email',
            account: 'acct_vendor',
            thread: 'thread_vendor',
            sender: '供应商',
            text: '收到，稍后答复')
      ]);
      expect(defer.status, MozeFollowUpStatus.newReply);
      final ok = mozeEvaluateFollowUpCase(c, [
        ev('g', 'email',
            account: 'acct_vendor',
            thread: 'thread_vendor',
            sender: '供应商',
            text: '已确认，周五交付')
      ]);
      expect(ok.status, MozeFollowUpStatus.fulfilled);
      expect(ok.acceptedEvidenceIds, ['g']);
      final rev = mozeEvaluateFollowUpCase(c, [
        ev('h', 'email',
            account: 'acct_vendor',
            thread: 'thread_vendor',
            text: '已确认',
            revoked: true)
      ]);
      expect(rev.status, isNot(MozeFollowUpStatus.fulfilled));
      final off = mozeEvaluateFollowUpCase(c, [
        ev('i', 'email',
            account: 'acct_vendor',
            thread: 'thread_vendor',
            text: '已确认',
            offline: true)
      ]);
      expect(off.status, MozeFollowUpStatus.unknown);
      expect(off.awaitingEvidence, isTrue);
      final knownReplyThenOffline = mozeEvaluateFollowUpCase(
          c.copyWith(status: MozeFollowUpStatus.newReply), [
        ev('i2', 'email',
            account: 'acct_vendor', thread: 'thread_vendor', offline: true)
      ]);
      expect(knownReplyThenOffline.status, MozeFollowUpStatus.newReply);
      final englishDeferred = mozeEvaluateFollowUpCase(c, [
        ev('j', 'email',
            account: 'acct_vendor',
            thread: 'thread_vendor',
            text: 'Not yet confirmed, I will confirm later.')
      ]);
      expect(englishDeferred.status, MozeFollowUpStatus.newReply);
      expect(mozeIsExternalConfirmationText('Unable to confirm delivery today'),
          isFalse);
      expect(mozeIsExternalConfirmationText('Confirmed, delivered Friday'),
          isTrue);
    });
    test(
        'bound contact address rejects same display name and own/assistant mail; source link survives state changes',
        () {
      final c = MozeFollowUpCase(
        id: 'bound_contact',
        workspace: 'local',
        category: MozeFollowUpCategory.waitingThem,
        title: '等确认',
        deliverable: '交付确认',
        dueAtMs: now + 3600000,
        createdAtMs: now - 1000,
        counterpartName: '供应商',
        counterpartAddress: 'supplier@example.test',
        counterpartAccountId: 'acct_vendor',
        counterpartThreadId: 'thread_vendor',
        sourceBotId: 'bot_1',
        sourceThreadId: 'chat_1',
        sourceMessageId: 'm1',
        allowedAccounts: const ['acct_vendor'],
        allowedThreadIds: const ['thread_vendor'],
        status: MozeFollowUpStatus.active,
      );
      final wrongAddress = mozeEvaluateFollowUpCase(c, [
        ev('same-name', 'email',
            account: 'acct_vendor',
            thread: 'thread_vendor',
            sender: '供应商 <other@example.test>',
            senderAddress: 'other@example.test',
            text: '已确认')
      ]);
      expect(wrongAddress.status, isNot(MozeFollowUpStatus.fulfilled));
      final ownMail = mozeEvaluateFollowUpCase(c, [
        ev('own', 'email',
            account: 'acct_vendor',
            thread: 'thread_vendor',
            sender: 'Me <me@example.test>',
            senderAddress: 'me@example.test',
            assistant: true,
            text: '已确认')
      ]);
      expect(ownMail.status, isNot(MozeFollowUpStatus.fulfilled));
      final confirmed = mozeEvaluateFollowUpCase(c, [
        ev('real', 'email',
            account: 'acct_vendor',
            thread: 'thread_vendor',
            sender: '供应商 <Supplier@Example.Test>',
            senderAddress: 'supplier@example.test',
            text: '已确认，周五交付')
      ]);
      expect(confirmed.status, MozeFollowUpStatus.fulfilled);

      final rescheduled = c.copyWith(
        status: MozeFollowUpStatus.snoozed,
        dueAtMs: now + 7200000,
      );
      expect(rescheduled.sourceBotId, 'bot_1');
      expect(rescheduled.sourceThreadId, 'chat_1');
      expect(rescheduled.sourceMessageId, 'm1');
      final replaced = rescheduled.copyWith(
        replaceSourceLink: true,
        sourceBotId: 'bot_2',
        sourceThreadId: 'chat_2',
        sourceMessageId: 'm2',
      );
      expect(replaced.sourceThreadId, 'chat_2');
      final cleared = replaced.copyWith(clearSourceLink: true);
      expect(cleared.sourceBotId, isNull);
      expect(cleared.sourceMessageId, isNull);
    });
    test(
        'reads authorized mail accounts and original message hits through existing bridges',
        () async {
      messenger.setMockMethodCallHandler(mozeFrontendChannel, (call) async {
        if (call.method == 'connectedAppsAction') {
          final args = Map<String, Object?>.from(call.arguments as Map);
          if (args['operation'] == 'inventory') {
            return jsonEncode({
              'ok': true,
              'data': {
                'services': {
                  'gmail': {
                    'connected': true,
                    'accounts': [
                      {
                        'id': 'ca_work',
                        'status': 'ACTIVE',
                        'alias': 'work@example.test',
                      }
                    ],
                  },
                  'googlecalendar': {
                    'connected': true,
                    'accounts': [
                      {'id': 'cal', 'status': 'ACTIVE'}
                    ],
                  },
                },
              },
            });
          }
          if (args['operation'] == 'email') {
            return jsonEncode({
              'ok': true,
              'data': {
                'state': 'connected',
                'accounts': [
                  {'address': 'direct@example.test'}
                ],
              },
            });
          }
        }
        if (call.method == 'searchMessages') {
          return [
            {
              'botId': 'bot_a',
              'threadId': 'thread_a',
              'messageId': 'msg_a',
              'title': '报价确认',
              'snippet': '请周五前确认',
            }
          ];
        }
        return null;
      });
      addTearDown(
          () => messenger.setMockMethodCallHandler(mozeFrontendChannel, null));
      final loaded =
          await MozeV070FollowUpSourceReader.shared.loadMailAccounts();
      expect(loaded.accounts.length, 2);
      final gmail =
          loaded.accounts.firstWhere((account) => account.service == 'gmail');
      expect(gmail.id, 'ca_work');
      expect(gmail.supportsAutoCheck, isTrue);
      final imap =
          loaded.accounts.firstWhere((account) => account.service == 'imap');
      expect(imap.supportsAutoCheck, isFalse);
      final hits = await MozeV070FollowUpSourceReader.shared
          .searchOriginalMessages('报价');
      expect(hits.single.messageId, 'msg_a');
      expect(hits.single.threadId, 'thread_a');
    });
    test(
        'mail evidence checker completes only a bound contact confirmation and marks unavailable source unknown',
        () async {
      final saved = <String, Object?>{};
      messenger.setMockMethodCallHandler(mozeFrontendChannel, (call) async {
        switch (call.method) {
          case 'getWidgetState':
            return null;
          case 'saveWidgetState':
            final args = Map<String, Object?>.from(call.arguments as Map);
            saved['${args['key']}'] = args['state'];
            return null;
          case 'connectedAppsAction':
            final args = Map<String, Object?>.from(call.arguments as Map);
            if (args['operation'] == 'inventory') {
              return jsonEncode({
                'ok': true,
                'data': {
                  'services': {
                    'gmail': {
                      'connected': true,
                      'accounts': [
                        {
                          'id': 'ca_bound',
                          'status': 'ACTIVE',
                          'alias': 'me@example.test',
                        }
                      ],
                    },
                  },
                },
              });
            }
            return jsonEncode({
              'ok': true,
              'data': {'state': 'signed-out', 'accounts': []},
            });
          case 'v070FollowUpMail':
            final args = Map<String, Object?>.from(call.arguments as Map);
            if (args['threadId'] == 'thread_offline') {
              return const {
                'ok': false,
                'code': 'source_unavailable',
                'messages': [],
              };
            }
            if (args['threadId'] == 'thread_no_mailbox') {
              return {
                'ok': true,
                'service': 'gmail',
                'accountId': 'ca_bound',
                'threadId': 'thread_no_mailbox',
                'mailboxAddress': '',
                'messages': [
                  {
                    'id': 'mail_no_mailbox',
                    'threadId': 'thread_no_mailbox',
                    'at': now + 100,
                    'from': 'Supplier <supplier@example.test>',
                    'senderAddress': 'supplier@example.test',
                    'subject': 'Re: quote',
                    'text': 'Confirmed, delivery on Friday',
                    'preview': 'Confirmed, delivery on Friday',
                    'cc': '',
                  }
                ],
              };
            }
            return {
              'ok': true,
              'service': 'gmail',
              'accountId': 'ca_bound',
              'threadId': 'thread_confirm',
              'mailboxAddress': 'me@example.test',
              'messages': [
                {
                  'id': 'mail_1',
                  'threadId': 'thread_confirm',
                  'at': now + 100,
                  'from': 'Supplier <supplier@example.test>',
                  'senderAddress': 'supplier@example.test',
                  'subject': 'Re: quote',
                  'text': 'Confirmed, delivery on Friday',
                  'preview': 'Confirmed, delivery on Friday',
                  'cc': '',
                }
              ],
            };
        }
        return null;
      });
      addTearDown(() async {
        messenger.setMockMethodCallHandler(mozeFrontendChannel, null);
        MozeAssistant700Store.shared.resetForTest();
      });
      final store = MozeAssistant700Store.shared..resetForTest();
      await store.ensureLoaded('mail_ws');
      await store.upsertCase(
        'mail_ws',
        MozeFollowUpCase(
          id: 'case_confirm',
          workspace: 'mail_ws',
          category: MozeFollowUpCategory.waitingThem,
          title: '等供应商确认',
          deliverable: '交付确认',
          dueAtMs: now + 3600000,
          createdAtMs: now,
          counterpartName: '供应商',
          counterpartAddress: 'supplier@example.test',
          counterpartAccountId: 'ca_bound',
          counterpartThreadId: 'thread_confirm',
          allowedAccounts: const ['ca_bound'],
          allowedThreadIds: const ['thread_confirm'],
          evidenceKind: 'external_confirmation',
          status: MozeFollowUpStatus.active,
        ),
      );
      await store.upsertCase(
        'mail_ws',
        MozeFollowUpCase(
          id: 'case_offline',
          workspace: 'mail_ws',
          category: MozeFollowUpCategory.waitingThem,
          title: '另一线程',
          deliverable: '确认',
          dueAtMs: now + 3600000,
          createdAtMs: now,
          counterpartName: '供应商',
          counterpartAddress: 'supplier@example.test',
          counterpartAccountId: 'ca_bound',
          counterpartThreadId: 'thread_offline',
          allowedAccounts: const ['ca_bound'],
          allowedThreadIds: const ['thread_offline'],
          evidenceKind: 'external_confirmation',
          status: MozeFollowUpStatus.active,
        ),
      );
      await store.upsertCase(
        'mail_ws',
        MozeFollowUpCase(
          id: 'case_reply_outage',
          workspace: 'mail_ws',
          category: MozeFollowUpCategory.waitingThem,
          title: '已有回复后来源离线',
          deliverable: '确认',
          dueAtMs: now + 3600000,
          createdAtMs: now,
          counterpartName: '供应商',
          counterpartAddress: 'supplier@example.test',
          counterpartAccountId: 'ca_bound',
          counterpartThreadId: 'thread_offline',
          allowedAccounts: const ['ca_bound'],
          allowedThreadIds: const ['thread_offline'],
          evidenceKind: 'external_confirmation',
          status: MozeFollowUpStatus.newReply,
        ),
      );
      await store.upsertCase(
        'mail_ws',
        MozeFollowUpCase(
          id: 'case_missing_account',
          workspace: 'mail_ws',
          category: MozeFollowUpCategory.waitingThem,
          title: '账号未连接',
          deliverable: '确认',
          dueAtMs: now + 3600000,
          createdAtMs: now,
          counterpartName: '供应商',
          counterpartAddress: 'supplier@example.test',
          counterpartAccountId: 'ca_removed',
          counterpartThreadId: 'thread_removed',
          allowedAccounts: const ['ca_removed'],
          allowedThreadIds: const ['thread_removed'],
          evidenceKind: 'external_confirmation',
          status: MozeFollowUpStatus.active,
        ),
      );
      await store.upsertCase(
        'mail_ws',
        MozeFollowUpCase(
          id: 'case_no_mailbox_identity',
          workspace: 'mail_ws',
          category: MozeFollowUpCategory.waitingThem,
          title: '无法确认邮箱自身地址',
          deliverable: '确认',
          dueAtMs: now + 3600000,
          createdAtMs: now,
          counterpartName: '供应商',
          counterpartAddress: 'supplier@example.test',
          counterpartAccountId: 'ca_bound',
          counterpartThreadId: 'thread_no_mailbox',
          allowedAccounts: const ['ca_bound'],
          allowedThreadIds: const ['thread_no_mailbox'],
          evidenceKind: 'external_confirmation',
          status: MozeFollowUpStatus.active,
        ),
      );
      final outcomes = await MozeV070FollowUpEvidenceChecker.shared
          .checkWorkspace('mail_ws', nowMs: now + 1000);
      expect(outcomes.length, 5);
      expect(outcomes.firstWhere((o) => o.caseId == 'case_confirm').status,
          MozeFollowUpStatus.fulfilled);
      expect(outcomes.firstWhere((o) => o.caseId == 'case_offline').status,
          MozeFollowUpStatus.unknown);
      expect(outcomes.firstWhere((o) => o.caseId == 'case_reply_outage').status,
          MozeFollowUpStatus.newReply);
      final missing =
          outcomes.firstWhere((o) => o.caseId == 'case_missing_account');
      expect(missing.status, MozeFollowUpStatus.unknown);
      expect(missing.code, 'account_not_connected');
      final noMailbox =
          outcomes.firstWhere((o) => o.caseId == 'case_no_mailbox_identity');
      expect(noMailbox.status, MozeFollowUpStatus.unknown);
      expect(noMailbox.code, 'mailbox_identity_unavailable');
      expect(
          store
              .casesFor('mail_ws')
              .firstWhere((c) => c.id == 'case_confirm')
              .status,
          MozeFollowUpStatus.fulfilled);
      expect(
          store
              .casesFor('mail_ws')
              .firstWhere((c) => c.id == 'case_offline')
              .status,
          MozeFollowUpStatus.unknown);
      expect(
          store
              .casesFor('mail_ws')
              .firstWhere((c) => c.id == 'case_reply_outage')
              .status,
          MozeFollowUpStatus.newReply);
      expect(
          store
              .casesFor('mail_ws')
              .firstWhere((c) => c.id == 'case_no_mailbox_identity')
              .status,
          MozeFollowUpStatus.unknown);
      expect(saved.keys, isNotEmpty);
    });
    test(
        'legacy cancelIfReplied keeps assistant-reply semantics; waiting device completes on file/receipt; nudge never sends',
        () {
      final legacy = makeCase(legacy: true);
      expect(
          mozeEvaluateFollowUpCase(legacy, [
            ev('a', 'chat_message', thread: 'chat_1', assistant: true)
          ]).status,
          MozeFollowUpStatus.fulfilled);
      final dev = MozeFollowUpCase(
          id: 'd1',
          workspace: 'local',
          category: MozeFollowUpCategory.waitingDeviceOrRun,
          title: '等文件',
          deliverable: '报价单.pdf',
          dueAtMs: now,
          createdAtMs: now - 100,
          evidenceKind: 'file_received',
          status: MozeFollowUpStatus.active);
      // A filename without a verified digest cannot complete a file arrival.
      expect(
          mozeEvaluateFollowUpCase(
              dev, [ev('f0', 'file_received', file: '报价单.pdf')]).status,
          isNot(MozeFollowUpStatus.fulfilled));
      expect(
          mozeEvaluateFollowUpCase(dev, [
            ev('f', 'file_received',
                file: '报价单.pdf',
                digest:
                    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa')
          ]).status,
          MozeFollowUpStatus.fulfilled);
      expect(mozeDraftFollowUpNudge(makeCase()), contains('不会自动发送'));
      // Suggestions stay inert even when matching evidence exists.
      final suggested = dev.copyWith(status: MozeFollowUpStatus.suggested);
      expect(
          mozeEvaluateFollowUpCase(
              suggested, [ev('s', 'manual', text: 'clicked')]).status,
          MozeFollowUpStatus.suggested);
    });
  });

  group('F5 watchers and diffs', () {
    test(
        'dry run zero write/notify; identical content time-only no notify; temp ignored',
        () {
      final rule = MozeWatchRule(
          id: 'r',
          workspace: 'local',
          name: '报价单变化',
          sourceKind: 'folder',
          scope: '/shared',
          condition: 'content_changed',
          action: 'notify',
          stopAtMs: 2000000000000,
          maxNotifications: 3);
      final f1 = const MozeWatchedFile(
          path: '/shared/q.pdf',
          name: 'quote.txt',
          modifiedMs: 10,
          bytes: 3,
          content: 'a:1',
          version: 'v1');
      final dry = mozeCheckFolderWatch(
          rule: rule, files: [f1], nowMs: 1000, dryRun: true);
      expect(dry.notifications, isEmpty);
      expect(dry.isDryRun, isTrue);
      expect(dry.nextRule.notifyCount, 0);
      expect(dry.nextRule.lastSnapshot, isNull);
      final live = mozeCheckFolderWatch(rule: rule, files: [f1], nowMs: 1000);
      expect(live.notifications.length, 1);
      expect(live.nextRule.notifyCount, 1);
      final same = mozeCheckFolderWatch(
          rule: live.nextRule,
          files: [
            const MozeWatchedFile(
                path: '/shared/q.pdf',
                name: 'quote.txt',
                modifiedMs: 5000,
                bytes: 3,
                content: 'a:1',
                version: 'v2')
          ],
          nowMs: 5000);
      expect(same.notifications, isEmpty);
      expect(same.nextRule.notifyCount, 1);
      final temp = mozeCheckFolderWatch(
          rule: live.nextRule,
          files: [
            const MozeWatchedFile(
                path: '/shared/.q.tmp',
                name: '.q.tmp',
                modifiedMs: 100,
                bytes: 9,
                content: 'x')
          ],
          nowMs: 1500);
      expect(temp.notifications, isEmpty);
    });

    test(
        'CSV diff reports column/value change; text diff line; binary reports verifiable change only; five rapid saves merge to one notification',
        () {
      const oldCsv = 'name,price,delivery\nA,120,周四\n';
      const newCsv = 'name,price,delivery\nA,135,周五\n';
      final rule = MozeWatchRule(
          id: 'r',
          workspace: 'local',
          name: '报价',
          sourceKind: 'folder',
          scope: '/shared',
          condition: 'content_changed',
          action: 'notify',
          stopAtMs: 2000000000000,
          maxNotifications: 9,
          lastSnapshot: {
            'q.csv': {
              'path': '/shared/q.csv',
              'modifiedMs': 1,
              'bytes': oldCsv.length,
              'content': oldCsv,
              'signature': 's0'
            }
          });
      final res = mozeCheckFolderWatch(
          rule: rule,
          files: [
            const MozeWatchedFile(
                path: '/shared/q.csv',
                name: 'q.csv',
                modifiedMs: 2,
                bytes: newCsv.length,
                content: newCsv,
                version: 'v2'),
          ],
          nowMs: 1000);
      expect(res.notifications.single, contains('price'));
      expect(res.notifications.single, contains('120'));
      expect(res.notifications.single, contains('135'));
      final binary = mozeEvaluateFileChange(
        current: const MozeWatchedFile(
            path: '/s/a.pdf',
            name: 'a.pdf',
            modifiedMs: 2,
            bytes: 999,
            content: null,
            version: 'v2'),
        previous: const MozeWatchedFile(
            path: '/s/a.pdf',
            name: 'a.pdf',
            modifiedMs: 1,
            bytes: 100,
            content: null,
            version: 'v1'),
      );
      expect(binary.changed, isTrue);
      expect(binary.canSummarize, isFalse);
      expect(binary.summary, contains('仅报告可验证变化'));
      // Five consecutive saves within debounce window -> 1 notification total.
      var r = MozeWatchRule(
          id: 'b',
          workspace: 'local',
          name: 'burst',
          sourceKind: 'folder',
          scope: '/shared',
          condition: 'content_changed',
          action: 'notify',
          stopAtMs: 2000000000000,
          maxNotifications: 9);
      var count = 0;
      var t = 1000;
      for (var i = 1; i <= 5; i++) {
        final content = 'a:$i';
        final out = mozeCheckFolderWatch(
            rule: r,
            files: [
              MozeWatchedFile(
                  path: '/shared/x.txt',
                  name: 'x.txt',
                  modifiedMs: t,
                  bytes: content.length,
                  content: content,
                  version: 'v$i')
            ],
            nowMs: t);
        count += out.notifications.length;
        r = out.nextRule;
        t += 300;
      }
      expect(count, 1);
      expect(r.notifyCount, 1);
    });

    test('paused/expired/offline/revoked permission handling', () {
      final base = MozeWatchRule(
          id: 'r',
          workspace: 'local',
          name: 'w',
          sourceKind: 'folder',
          scope: '/shared',
          condition: 'content_changed',
          action: 'notify',
          stopAtMs: 1000,
          maxNotifications: 3);
      final file = const MozeWatchedFile(
          path: '/shared/a',
          name: 'a.txt',
          modifiedMs: 1,
          bytes: 1,
          content: 'x');
      expect(
          mozeCheckFolderWatch(
                  rule: base,
                  files: [file],
                  nowMs: 500,
                  permissionGranted: false)
              .notifications,
          isEmpty);
      expect(
          mozeCheckFolderWatch(
                  rule: base,
                  files: [file],
                  nowMs: 500,
                  permissionGranted: false)
              .checkedFiles,
          0);
      expect(
          mozeCheckFolderWatch(
                  rule: base, files: [file], nowMs: 500, online: false)
              .nextRule
              .offlineGaps,
          isNotEmpty);
      expect(
          mozeCheckFolderWatch(
                  rule: base.copyWith(paused: true), files: [file], nowMs: 500)
              .notifications,
          isEmpty);
      expect(
          mozeCheckFolderWatch(rule: base, files: [file], nowMs: 2000)
              .notifications,
          isEmpty);
    });

    test(
        'quiet hours defer across midnight using the supplied offset and keep alerts through delivery',
        () {
      // 23:30 at UTC+05:30 on 19 Dec.
      final late = DateTime.utc(2026, 12, 19, 18, 0).millisecondsSinceEpoch;
      const halfHourZone = 330;
      expect(mozeInQuietHours(late, halfHourZone, 22, 7), isTrue);
      final due = mozeAlertDeliveryDueMs(late, halfHourZone, 22, 7);
      expect(mozeFormatLocalTime(due, halfHourZone), '07:00');
      expect(mozeLocalDayKey(due, halfHourZone), '2026-12-20');
      expect(
        mozeAlertRetainedAt(
          due + 4 * 60 * 1000,
          late,
          halfHourZone,
          22,
          7,
        ),
        isTrue,
      );
      expect(
        mozeAlertRetainedAt(
          due + 6 * 60 * 1000,
          late,
          halfHourZone,
          22,
          7,
        ),
        isFalse,
      );
      // 06:30 at UTC-05:00 is still quiet; the device's own timezone must not
      // influence the boundary.
      final early = DateTime.utc(2026, 12, 20, 11, 30).millisecondsSinceEpoch;
      const westZone = -300;
      expect(mozeInQuietHours(early, westZone, 22, 7), isTrue);
      expect(
        mozeFormatLocalTime(
          mozeFirstTimeAfterQuietHours(early, westZone, 22, 7),
          westZone,
        ),
        '07:00',
      );
      // Daytime is never deferred.
      final noon = DateTime.utc(2026, 12, 20, 3, 0).millisecondsSinceEpoch;
      expect(mozeAlertDeliveryDueMs(noon, 540, 22, 7), noon);
    });

    test(
        'pending alerts persist and reload instead of being cancelled on restart',
        () async {
      final saved = <String, Object?>{};
      messenger.setMockMethodCallHandler(mozeFrontendChannel, (call) async {
        if (call.method == 'getWidgetState') {
          return saved['${(call.arguments as Map)['key']}'];
        }
        if (call.method == 'saveWidgetState') {
          final args = Map<String, Object?>.from(call.arguments as Map);
          saved['${args['key']}'] = args['state'];
          return null;
        }
        return null;
      });
      addTearDown(
          () => messenger.setMockMethodCallHandler(mozeFrontendChannel, null));
      final store = MozeAssistant700Store.shared..resetForTest();
      await store.ensureLoaded('local');
      final due = DateTime.now().millisecondsSinceEpoch + 120000;
      await store.addAlerts('local', [
        {
          'reminderId': 'v070_watch_rule_1',
          'dueAtMs': due,
          'title': '共享目录有新报价',
          'body': '单价 120 → 135',
          'targetKind': 'watch',
          'targetRef': 'rule',
          'createdAtMs': DateTime.now().millisecondsSinceEpoch,
        }
      ]);
      final key = MozeAssistant700Store.storageKey('local');
      expect((saved[key] as Map)['alerts'], isA<List>());
      store.resetForTest();
      expect(await store.ensureLoaded('local'), isTrue);
      final restored = store.alertsFor('local');
      expect(restored.single['reminderId'], 'v070_watch_rule_1');
      expect(restored.single['dueAtMs'], due);
      await store.removeAlerts('local', prefix: 'v070_watch_rule_');
      expect(store.alertsFor('local'), isEmpty);
      store.resetForTest();
    });
  });

  group('F6 delegation plans and receipts', () {
    test(
        'file transfer plan validates capabilities, transfers only selected and survives lost receipt idempotently',
        () {
      final plan = mozePlanMacFileTransfer(
        planId: 'p1',
        workspace: 'local',
        macDeviceId: 'mac1',
        recipientDeviceId: 'phone',
        candidates: const [
          MozeDelegationCandidate(
              id: 'a',
              name: 'quote.pdf',
              path: '/shared/quote.pdf',
              version: 'v1',
              modifiedMs: 1,
              bytes: 10,
              digest: 'aaa'),
          MozeDelegationCandidate(
              id: 'b',
              name: 'quote.pdf',
              path: '/shared/old/quote.pdf',
              version: 'v2',
              modifiedMs: 2,
              bytes: 12,
              digest: 'bbb'),
        ],
        nowMs: 100,
        requestedName: 'quote.pdf',
      );
      final noPerm = mozeValidateDelegationPlan(plan, {
        'phone': {'pair'},
        'mac:mac1': {'pair', 'assistantFiles'}, // no transferFile
      }, pairedDevices: {
        'phone',
        'mac:mac1'
      });
      expect(noPerm.ok, isFalse);
      expect(noPerm.errors.any((e) => e.contains('transferFile')), isTrue);
      final okCaps = mozeValidateDelegationPlan(plan, {
        'phone': {'pair', 'transferFile'},
        'mac:mac1': {'pair', 'assistantFiles', 'transferFile'},
      }, pairedDevices: {
        'phone',
        'mac:mac1'
      });
      expect(okCaps.ok, isTrue);
      var p = mozeApplyDelegationEvent(
              plan,
              const MozeDelegationEvent(
                  kind: 'select', selectedFileId: 'b', fileVersion: 'v2'))
          .plan;
      expect(p.selectedFileId, 'b');
      p = mozeApplyDelegationEvent(
              p,
              const MozeDelegationEvent(
                  kind: 'stepStarted', stepId: 'transfer'))
          .plan;
      p = mozeApplyDelegationEvent(
              p,
              const MozeDelegationEvent(
                  kind: 'receiptLost', stepId: 'transfer'))
          .plan;
      expect(p.status, 'needsVerify');
      p = mozeApplyDelegationEvent(
              p,
              const MozeDelegationEvent(
                  kind: 'verifyExisting',
                  stepId: 'transfer',
                  receiptId: 'r1',
                  digest: 'bbb'),
              verifyFoundOutput: true)
          .plan;
      final done = p.steps.firstWhere((s) => s.id == 'transfer');
      expect(done.status, MozeDelegationStepStatus.done);
      final dup = mozeApplyDelegationEvent(
          p,
          const MozeDelegationEvent(
              kind: 'stepSucceeded', stepId: 'transfer', receiptId: 'r1'));
      expect(dup.duplicate, isTrue);
      expect(dup.plan.receipts['transfer'], 'r1');
      final verify = p.steps.firstWhere((s) => s.id == 'verify');
      expect(verify.status, MozeDelegationStepStatus.ready);
      final cancelled =
          mozeApplyDelegationEvent(p, const MozeDelegationEvent(kind: 'cancel'))
              .plan;
      expect(cancelled.steps.firstWhere((s) => s.id == 'transfer').status,
          MozeDelegationStepStatus.done);
      expect(cancelled.steps.firstWhere((s) => s.id == 'verify').status,
          MozeDelegationStepStatus.cancelled);
      final replaced = mozeApplyDelegationEvent(plan,
          const MozeDelegationEvent(kind: 'fileReplaced', fileVersion: 'v3'));
      expect(replaced.needsConfirmation, isTrue);
      expect(
          replaced.plan.steps
              .firstWhere((s) => s.id == 'select')
              .needsReconfirm,
          isTrue);
      expect(
          mozeApplyDelegationEvent(
                  replaced.plan,
                  const MozeDelegationEvent(
                      kind: 'stepStarted', stepId: 'transfer'))
              .needsConfirmation,
          isTrue);
      final selectedBeforeReplace = mozeApplyDelegationEvent(
              plan,
              const MozeDelegationEvent(
                  kind: 'select', selectedFileId: 'b', fileVersion: 'v2'))
          .plan;
      final invalidatedSameSelected = mozeApplyDelegationEvent(
              selectedBeforeReplace,
              const MozeDelegationEvent(
                  kind: 'fileReplaced', fileVersion: 'v2'))
          .plan;
      expect(invalidatedSameSelected.status, 'awaitingUser');
      final renewed = mozeApplyDelegationEvent(
          invalidatedSameSelected,
          const MozeDelegationEvent(
              kind: 'select', selectedFileId: 'b', fileVersion: 'v2'));
      expect(renewed.plan.status, 'running');
      expect(
          renewed.plan.steps
              .firstWhere((s) => s.id == 'transfer')
              .needsReconfirm,
          isFalse);
      expect(
          renewed.plan.steps.firstWhere((s) => s.id == 'verify').needsReconfirm,
          isFalse);
      expect(
          mozeApplyDelegationEvent(
                  renewed.plan,
                  const MozeDelegationEvent(
                      kind: 'stepStarted', stepId: 'transfer'))
              .needsConfirmation,
          isFalse);
      // Choosing a different version invalidates old transfer/verification
      // receipts and makes only the newly selected file eligible.
      final reselected = mozeApplyDelegationEvent(
              p,
              const MozeDelegationEvent(
                  kind: 'select', selectedFileId: 'a', fileVersion: 'v1'))
          .plan;
      final resetTransfer =
          reselected.steps.firstWhere((s) => s.id == 'transfer');
      expect(reselected.selectedFileId, 'a');
      expect(resetTransfer.status, MozeDelegationStepStatus.ready);
      expect(resetTransfer.inputVersion, 'v1');
      expect(resetTransfer.receiptId, isNull);
      expect(reselected.receipts['transfer'], isNull);
      expect(reselected.steps.firstWhere((s) => s.id == 'verify').status,
          MozeDelegationStepStatus.pending);
    });

    test(
        'meeting prep doc plan keeps selected directory and lists missing fields',
        () {
      final plan = mozePlanMeetingPrepDoc(
        planId: 'p2',
        workspace: 'local',
        macDeviceId: 'mac1',
        noticeTitle: '明日会议',
        materials: const ['a.pdf', 'b.pdf'],
        targetDir: '/Users/test/meeting-only',
        missingFields: const ['会议地点'],
        nowMs: 1,
      );
      expect(plan.targetDir, '/Users/test/meeting-only');
      expect(plan.steps.first.status, MozeDelegationStepStatus.awaitingUser);
      expect(plan.steps.first.expectedResult, contains('会议地点'));
      expect(
          plan.steps.any((s) => s.expectedResult.contains('不扩大搜索范围')), isTrue);
      final invalidated = mozeApplyDelegationEvent(
          plan, const MozeDelegationEvent(kind: 'fileReplaced'));
      expect(invalidated.needsConfirmation, isTrue);
      expect(invalidated.plan.status, 'awaitingUser');
      final confirmed = mozeApplyDelegationEvent(
          invalidated.plan, const MozeDelegationEvent(kind: 'confirm'));
      expect(confirmed.plan.status, 'running');
      expect(confirmed.plan.steps.any((s) => s.needsReconfirm), isFalse);
      expect(
          mozeApplyDelegationEvent(
                  confirmed.plan,
                  const MozeDelegationEvent(
                      kind: 'stepStarted', stepId: 'deliverToMac'))
              .needsConfirmation,
          isFalse);
    });

    test(
        'controller revalidates changed identity/destination and persists idempotent receipts',
        () async {
      final persisted = <String, Object?>{};
      var candidates = <Map<String, Object?>>[
        {
          'id': 'quote-latest',
          'name': 'quote.pdf',
          'relativePath': 'latest/quote.pdf',
          'version': 'v1',
          'modifiedMs': 1000,
          'bytes': 100,
          'sha256': 'a' * 64,
        }
      ];
      var fetchCalls = 0;
      var verifyCalls = 0;
      messenger.setMockMethodCallHandler(mozeFrontendChannel, (call) async {
        final args = call.arguments is Map
            ? Map<String, Object?>.from(call.arguments as Map)
            : <String, Object?>{};
        switch (call.method) {
          case 'getWidgetState':
            return persisted['${args['key']}'];
          case 'saveWidgetState':
            persisted['${args['key']}'] = args['state'];
            return null;
          case 'v070ComputerCapabilities':
            return {
              'ok': true,
              'paired': true,
              'capabilities': {
                'pair': true,
                'transferFile': true,
                'assistantFiles': true,
              },
            };
          case 'v070DelegateList':
            return {'ok': true, 'candidates': candidates};
          case 'v070DelegateFetch':
            fetchCalls++;
            return {
              'ok': true,
              'status': 'received',
              'path': '/phone/Moze/inbox/quote.pdf',
              'sha256': args['sha256'],
              'reused': false,
            };
          case 'v070DelegateVerify':
            verifyCalls++;
            return {
              'ok': true,
              'status': 'verified',
              'location': '/Mac/prep/meeting-checklist.md',
              'sha256': 'c' * 64,
              'bytes': 25,
            };
        }
        return null;
      });
      final store = MozeAssistant700Store.shared..resetForTest();
      final controller = MozeV070DelegationController.shared..resetForTest();
      addTearDown(() async {
        messenger.setMockMethodCallHandler(mozeFrontendChannel, null);
        store.resetForTest();
        controller.resetForTest();
      });
      await store.ensureLoaded('f6_ws');
      const candidateV1 = MozeDelegationCandidate(
        id: 'quote-latest',
        name: 'quote.pdf',
        path: 'latest/quote.pdf',
        version: 'v1',
        modifiedMs: 1000,
        bytes: 100,
        digest:
            'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
      );
      final created = await controller.createFileTransferPlan(
        workspace: 'f6_ws',
        deviceId: 'mac1',
        deviceLabel: 'Office Mac',
        candidates: const [candidateV1],
        requestedName: 'quote.pdf',
      );
      final planId = created.plan!.id;
      await controller.selectCandidate('f6_ws', planId, candidateV1);

      // Simulate restart and a same-id source file replaced on Mac.
      candidates = [
        {
          'id': 'quote-latest',
          'name': 'quote.pdf',
          'relativePath': 'latest/quote.pdf',
          'version': 'v2',
          'modifiedMs': 2000,
          'bytes': 120,
          'sha256': 'b' * 64,
        }
      ];
      controller.resetForTest();
      final stale = await controller.sendSelectedToPhone(
        'f6_ws',
        planId,
        userConfirmed: true,
      );
      expect(stale['status'], 'changed');
      expect(stale['code'], 'needs_reconfirmation');
      expect(fetchCalls, 0);
      final invalidated =
          store.plansFor('f6_ws').firstWhere((p) => p.id == planId);
      expect(invalidated.status, 'awaitingUser');
      expect(
          invalidated.steps
              .firstWhere((s) => s.id == 'transfer')
              .needsReconfirm,
          isTrue);

      final candidateV2 = MozeDelegationCandidate(
        id: 'quote-latest',
        name: 'quote.pdf',
        path: 'latest/quote.pdf',
        version: 'v2',
        modifiedMs: 2000,
        bytes: 120,
        digest: 'b' * 64,
      );
      await controller.selectCandidate('f6_ws', planId, candidateV2);
      final renewedPlan =
          store.plansFor('f6_ws').firstWhere((p) => p.id == planId);
      expect(renewedPlan.status, 'running');
      expect(renewedPlan.steps.any((s) => s.needsReconfirm), isFalse);

      final sent = await controller.sendSelectedToPhone(
        'f6_ws',
        planId,
        userConfirmed: true,
      );
      expect(sent['ok'], isTrue);
      expect(sent['status'], 'received');
      expect(fetchCalls, 1);
      final done = store.plansFor('f6_ws').firstWhere((p) => p.id == planId);
      expect(done.status, 'done');
      expect(done.receipts['file_destination'], 'task');
      expect(done.steps.firstWhere((s) => s.id == 'verify').status,
          MozeDelegationStepStatus.done);

      // Restart from persisted state: no second fetch for the same receipt.
      store.resetForTest();
      controller.resetForTest();
      expect(await store.ensureLoaded('f6_ws'), isTrue);
      final persistedPlan =
          store.plansFor('f6_ws').firstWhere((p) => p.id == planId);
      expect(persistedPlan.status, 'done');
      final repeated = await controller.sendSelectedToPhone(
        'f6_ws',
        planId,
        userConfirmed: true,
      );
      expect(repeated['status'], 'already_completed');
      expect(fetchCalls, 1);

      // Destination preference change invalidates the old confirmation.
      final second = await controller.createFileTransferPlan(
        workspace: 'f6_ws',
        deviceId: 'mac1',
        deviceLabel: 'Office Mac',
        candidates: [candidateV2],
        requestedName: 'quote.pdf',
      );
      final secondId = second.plan!.id;
      await controller.selectCandidate('f6_ws', secondId, candidateV2);
      await store.upsertPreference(
        'f6_ws',
        MozePreference(
          id: 'pref_destination',
          kind: MozePrefKind.fileDestination,
          scope: MozePrefScope.global,
          source: MozePrefSource.explicit,
          value: 'inbox',
          createdAtMs: DateTime.now().millisecondsSinceEpoch,
          workspace: 'f6_ws',
        ),
      );
      final changedDestination = await controller.sendSelectedToPhone(
        'f6_ws',
        secondId,
        userConfirmed: true,
      );
      expect(changedDestination['status'], 'needs_reconfirmation');
      expect(fetchCalls, 1);
      await controller.selectCandidate('f6_ws', secondId, candidateV2);
      final sentToInbox = await controller.sendSelectedToPhone(
        'f6_ws',
        secondId,
        userConfirmed: true,
      );
      expect(sentToInbox['status'], 'received');
      expect(sentToInbox['destination'], 'inbox');
      expect(fetchCalls, 2);

      // Prep verification rejects a stale confirmation and works after renewal.
      final prep = await controller.createPrepPlan(
        workspace: 'f6_ws',
        deviceId: 'mac1',
        deviceLabel: 'Office Mac',
        noticeTitle: '明日会议',
        materials: const ['agenda.pdf'],
        missingFields: const [],
        targetDir: '/Mac/prep',
      );
      final prepId = prep.plan!.id;
      await store.applyPlanEvent(
        'f6_ws',
        prepId,
        const MozeDelegationEvent(kind: 'fileReplaced'),
      );
      final blocked = await controller.verifyPrepDoc('f6_ws', prepId);
      expect(blocked['status'], 'needs_reconfirmation');
      expect(verifyCalls, 0);
      await controller.confirmUpdatedInputs('f6_ws', prepId);
      final verified = await controller.verifyPrepDoc('f6_ws', prepId);
      expect(verified['ok'], isTrue);
      expect(verified['status'], 'verified');
      expect(verifyCalls, 1);
    });
  });

  group('F7 preferences', () {
    final now = 100000;
    test(
        'explicit global 10min plus one-off 20min; next event returns 10 with provenance; project lock; ignore memory',
        () {
      final prefs = [
        const MozePreference(
            id: 'g',
            kind: MozePrefKind.earlyArrival,
            scope: MozePrefScope.global,
            source: MozePrefSource.explicit,
            value: 10,
            createdAtMs: 1,
            workspace: 'local',
            label: '会议提前 10 分钟',
            sourceRef: '你的会议偏好'),
        const MozePreference(
            id: 'o',
            kind: MozePrefKind.earlyArrival,
            scope: MozePrefScope.oneOff,
            source: MozePrefSource.explicit,
            value: 20,
            createdAtMs: 2,
            workspace: 'local',
            eventId: 'e1',
            sourceRef: '本次例外'),
      ];
      final r1 = mozeResolvePreference(
          prefs: prefs,
          kind: MozePrefKind.earlyArrival,
          workspace: 'local',
          nowMs: now,
          eventId: 'e1');
      expect(r1.value, 20);
      expect(r1.scope, MozePrefScope.oneOff);
      final r2 = mozeResolvePreference(
          prefs: prefs,
          kind: MozePrefKind.earlyArrival,
          workspace: 'local',
          nowMs: now,
          eventId: 'e2');
      expect(r2.value, 10);
      expect(r2.sourceLabel, contains('提前 10 分钟，来自你的会议偏好'));
      final ignored = mozeResolvePreference(
          prefs: prefs,
          kind: MozePrefKind.earlyArrival,
          workspace: 'local',
          nowMs: now,
          eventId: 'e1',
          ignoreMemory: true);
      expect(ignored.value, isNull);
      expect(ignored.sourceLabel, contains('需手动填写'));
      final wrongWs = mozeResolvePreference(
          prefs: prefs,
          kind: MozePrefKind.earlyArrival,
          workspace: 'mac:studio',
          nowMs: now,
          eventId: 'e1');
      expect(wrongWs.value, isNull);
    });
    test(
        'suggestions require repeated occurrence and stay inactive; sensitive text rejected; forget removes',
        () async {
      messenger.setMockMethodCallHandler(mozeFrontendChannel, (call) async {
        if (call.method == 'getWidgetState') return null;
        return null;
      });
      addTearDown(
          () => messenger.setMockMethodCallHandler(mozeFrontendChannel, null));
      expect(
          mozeSuggestPreferenceFromHistory(
              seenValues: [10],
              kind: MozePrefKind.earlyArrival,
              id: 's',
              workspace: 'local',
              nowMs: now),
          isNull);
      final s = mozeSuggestPreferenceFromHistory(
          seenValues: [10, 10],
          kind: MozePrefKind.earlyArrival,
          id: 's',
          workspace: 'local',
          nowMs: now);
      expect(s, isNotNull);
      expect(s!.source, MozePrefSource.suggested);
      expect(s.active, isFalse);
      expect(mozeIsSensitivePreferenceText('我的密码是 abc'), isTrue);
      final store = MozeAssistant700Store.shared..resetForTest();
      await store.upsertPreference(
          'local',
          const MozePreference(
              id: 'p',
              kind: MozePrefKind.earlyArrival,
              scope: MozePrefScope.global,
              source: MozePrefSource.explicit,
              value: 10,
              createdAtMs: 1,
              workspace: 'local'));
      expect(await store.forgetPreference('local', 'p'), isTrue);
      expect(store.prefsFor('local'), isEmpty);
      store.resetForTest();
    });
  });

  group('F8 voice session', () {
    test(
        'three turns with two corrections and one barge-in produce one confirmed candidate; stale callbacks ignored; no raw audio',
        () {
      final c = MozeVoiceController();
      c.start();
      final turn = c.snapshot.turnId;
      expect(c.snapshot.phase, MozeVoicePhase.listening);
      c.onPartial('周五下午三点', turnId: turn);
      expect(c.snapshot.phase, MozeVoicePhase.transcribing);
      c.onFinal('周五下午三点去 A 楼开会，提前十分钟到，带最新报价单',
          turnId: turn, tzOffsetMinutes: 540);
      expect(c.snapshot.phase, MozeVoicePhase.speaking);
      expect(c.snapshot.draft!.location, 'A楼');
      // Barge-in while speaking: stop speaking then continue same session.
      c.interruptSpeech();
      expect(c.snapshot.phase, MozeVoicePhase.listening);
      final turn2 = c.snapshot.turnId;
      // Stale audio from the interrupted turn is ignored.
      c.onFinal('过期一遍', turnId: turn, tzOffsetMinutes: 540);
      c.onFinal('从家里过去要 35 分钟，没收到供应商的确认就两点提醒我',
          turnId: turn2, tzOffsetMinutes: 540);
      expect(c.snapshot.draft!.travelMinutes, 35);
      final before = c.snapshot.draft!;
      c.onFinal('改成四点，地点不变', turnId: turn2, tzOffsetMinutes: 540);
      final after = c.snapshot.draft!;
      expect(after.id, before.id);
      expect(mozeFormatLocalTime(after.startAtMs!, 540), '16:00');
      expect(after.bringItems, ['最新报价单']);
      expect(c.history.length, 3);
      c.stop();
      expect(c.snapshot.phase, MozeVoicePhase.idle);
      expect(c.snapshot.rawAudioStored, isFalse);
      // Stale audio callback after stop/new turn cannot write back.
      final oldTurn = turn;
      c.onPartial('过期识别', turnId: oldTurn);
      c.onFinal('过期识别', turnId: oldTurn, tzOffsetMinutes: 540);
      expect(c.history.length, 3);
      c.start();
      final confirmed = c.confirmCandidate();
      // Draft survived stop; explicit confirmation marks it confirmed only now.
      expect(confirmed, isNotNull);
      expect(confirmed!.confirmed, isTrue);
    });
    test('route changes stop safely; text-only does not enter speaking', () {
      final c = MozeVoiceController();
      c.start(textOnly: true);
      c.onFinal('明天上午10点开会', tzOffsetMinutes: 540);
      expect(c.snapshot.phase, MozeVoicePhase.transcribing);
      c.onRouteChange('bluetooth_lost');
      expect(c.snapshot.phase, MozeVoicePhase.idle);
      expect(c.snapshot.notice, contains('蓝牙'));
    });
  });

  group('F3 today briefing', () {
    final now =
        DateTime.utc(2026, 12, 19, 5, 0).millisecondsSinceEpoch; // 14:00 JST
    test(
        'dedupe, sort, diff, mute, workspace isolation, unavailable source vs empty',
        () {
      final ev = MozeScheduleEvent(
          id: 'e1',
          workspace: 'local',
          title: '开会',
          startAtMs: now + 3600000,
          endAtMs: now + 7200000,
          earlyArrivalMinutes: 10,
          travelMinutes: 35,
          tzOffsetMinutes: 540,
          reminders: [
            MozeScheduleReminder(
                id: 'r1',
                atMs: now,
                kind: 'followup',
                label: '确认是否收到',
                fixedClock: true)
          ]);
      final extraDup = MozeTodayItem(
          id: 'event:e1:depart',
          workspace: 'local',
          kind: 'departure',
          title: '14:15 出发',
          detail: '开会',
          dueAtMs: now + 900000,
          sourceIds: const ['other']);
      final otherWs = MozeScheduleEvent(
          id: 'e2',
          workspace: 'mac:studio',
          title: '另一工作区',
          startAtMs: now + 60000,
          endAtMs: now + 120000);
      final list = mozeBuildTodayBriefing(
          workspace: 'local',
          nowMs: now,
          events: [ev, otherWs],
          extras: [extraDup],
          unavailableSources: const ['邮件']);
      expect(list.any((i) => i.title == '另一工作区'), isFalse);
      expect(list.where((i) => i.id == 'event:e1:depart').length, 1);
      expect(
          list.firstWhere((i) => i.id == 'event:e1:depart').sourceIds.toSet(),
          {'e1', 'other'});
      expect(list.any((i) => i.kind == 'source' && i.title.contains('邮件')),
          isTrue);
      final next = mozeBuildTodayBriefing(
          workspace: 'local',
          nowMs: now + 60000,
          events: [
            ev.copyWith(
                startAtMs: ev.startAtMs + 3600000,
                endAtMs: ev.endAtMs + 3600000)
          ],
          unavailableSources: const []);
      final diff = mozeDiffBriefings(list, next);
      expect(diff.rescheduled.any((i) => i.id == 'event:e1:start'), isTrue);
      expect(diff.resolved.any((i) => i.kind == 'source'), isTrue);
      final muted = mozeBuildTodayBriefing(
          workspace: 'local',
          nowMs: now,
          events: [ev],
          mutedIds: const {'event:e1:depart'});
      expect(muted.firstWhere((i) => i.id == 'event:e1:depart').muted, isTrue);
      expect(
          mozeInQuietHours(
              DateTime.utc(2026, 12, 19, 14, 30).millisecondsSinceEpoch,
              540,
              22,
              7),
          isTrue);
      expect(
          mozeInQuietHours(
              DateTime.utc(2026, 12, 19, 2, 30).millisecondsSinceEpoch,
              540,
              22,
              7),
          isFalse);
    });
  });

  group('U16 launch callback freshness', () {
    test(
        'fresh callbacks are accepted and stale or malformed timestamps rejected',
        () {
      final fresh = MozeLaunchTarget.parse({
        'eventId': 'evt-fresh',
        'botId': 'bot-1',
        'launchAtMs': 1000,
      })!;
      expect(fresh.isExpiredAt(1000), isFalse);
      expect(fresh.isExpiredAt(1000 + mozeLaunchCallbackMaxAgeMs), isFalse);
      expect(fresh.isExpiredAt(1000 + mozeLaunchCallbackMaxAgeMs + 1), isTrue);
      final explicit = MozeLaunchTarget.parse({
        'eventId': 'evt-exp',
        'botId': 'bot-1',
        'launchAtMs': 1000,
        'expiresAtMs': 2000,
      })!;
      expect(explicit.isExpiredAt(2000), isFalse);
      expect(explicit.isExpiredAt(2001), isTrue);
      // Legacy hosts without a timestamp remain accepted for compatibility.
      expect(
          MozeLaunchTarget.parse({'eventId': 'legacy', 'botId': 'bot-1'})!
              .isExpiredAt(999999999),
          isFalse);
      expect(
          MozeLaunchTarget.parse({
            'eventId': 'bad-time',
            'botId': 'bot-1',
            'launchAtMs': 'yesterday',
          }),
          isNull);
    });
  });
}
