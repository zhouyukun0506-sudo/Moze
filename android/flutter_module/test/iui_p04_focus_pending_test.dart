import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/features/v070/action_schedule_700.dart';
import 'package:openmausbot_flutter/features/v070/assistant_store_700.dart';
import 'package:openmausbot_flutter/features/v070/delegation_voice_700.dart';
import 'package:openmausbot_flutter/features/v070/followup_watch_700.dart';
import 'package:openmausbot_flutter/features/v070/unified_pending_080.dart';
import 'package:openmausbot_flutter/features/v070/v070_assistant_center.dart';
import 'package:openmausbot_flutter/features/v070/v070_followups_page.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const ws = 'local';
  final now = DateTime.now().millisecondsSinceEpoch;
  late Map<String, Map<String, Object?>> widgetState;

  setUp(() {
    widgetState = {};
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('com.openmausbot.android/frontend'), (call) async {
      if (call.method == 'getWidgetState') {
        return widgetState['${(call.arguments as Map)['key']}'] ?? <String, Object?>{};
      }
      if (call.method == 'saveWidgetState') {
        final args = call.arguments as Map;
        widgetState['${args['key']}'] = Map<String, Object?>.from(args['state'] as Map);
        return null;
      }
      if (call.method == 'v070CalendarStatus') {
        return {'platform': 'test', 'available': true, 'readGranted': false, 'writeGranted': false};
      }
      return null;
    });
  });

  MozeFollowUpCase makeCase({
    required String id,
    required MozeFollowUpStatus status,
    required MozeFollowUpCategory category,
    String title = '合同确认',
    String? reminderId,
    String? account = 'acct1',
    String? thread = 'thread-1',
  }) =>
      MozeFollowUpCase(
        id: id,
        workspace: ws,
        category: category,
        title: title,
        deliverable: '合同 PDF',
        deliverableName: 'contract.pdf',
        dueAtMs: now + 3600000,
        createdAtMs: now - 3600000,
        status: status,
        reminderId: reminderId,
        counterpartAccountId: account,
        counterpartThreadId: thread,
        counterpartAddress: 'partner@example.test',
        counterpartName: '合作方',
        allowedAccounts: account == null ? const [] : [account],
        allowedThreadIds: thread == null ? const [] : [thread],
        evidenceKind: 'external_confirmation',
        evidenceSourceId: thread,
      );

  test('focusFor returns null when idle (home collapses) and one most relevant when urgent', () async {
    final store = MozeAssistant700Store.shared;
    store.resetForTest();
    final center = MozeV070AssistantCenter.shared;
    final idle = center.focusFor(ws, nowMs: now, tzOffsetMinutes: 0);
    expect(idle, isNull, reason: 'no urgent items -> focus null -> home focus area stays collapsed');

    // Insert a schedule event with near departure to populate today items.
    await store.upsertEvent(ws, MozeScheduleEvent(
      id: 'ev-soon', workspace: ws, title: '临近出发去机场',
      startAtMs: now + 3600000, endAtMs: now + 7200000,
      kind: MozeScheduleKind.fixed, movable: true, locked: false,
      travelMinutes: 35, earlyArrivalMinutes: 10,
    ));
    final focused = center.focusFor(ws, nowMs: now, tzOffsetMinutes: 0);
    expect(focused, isNotNull);
    expect(center.focusFor(ws, nowMs: now, tzOffsetMinutes: 0)!.id, focused!.id,
        reason: 'focus is deterministic single item');
  });

  test('store + evidence evaluator separate reply received vs fulfilled vs unverified', () async {
    final store = MozeAssistant700Store.shared;
    store.resetForTest();
    final base = makeCase(
      id: 'case_c1', status: MozeFollowUpStatus.active, category: MozeFollowUpCategory.waitingThem,
    );
    await store.upsertCase(ws, base);

    // 1. Normal non-confirmation email reply from bound sender -> newReply (未兑现), not completed.
    final replyEv = MozeEvidenceEvent(
      id: 'e-reply', kind: 'email', atMs: now - 600000,
      accountId: 'acct1', threadId: 'thread-1', senderAddress: 'partner@example.test',
      text: '合同我还在看，明天给你最终版，稍等。',
    );
    final afterReply = await store.applyFollowUpEvidence(ws, 'case_c1', [replyEv]);
    expect(afterReply!.status, MozeFollowUpStatus.newReply);
    expect(afterReply.status, isNot(MozeFollowUpStatus.fulfilled));

    // 2. Auto-reply / CC / fromAssistant / wrong account are ignored (stay non-fulfilled).
    final ignored = await store.applyFollowUpEvidence(ws, 'case_c1', [
      MozeEvidenceEvent(id: 'e-auto', kind: 'email', atMs: now - 500000, autoReply: true,
          accountId: 'acct1', threadId: 'thread-1', text: '自动回复：已收到'),
      MozeEvidenceEvent(id: 'e-wrong-acc', kind: 'email', atMs: now - 490000,
          accountId: 'other-acct', threadId: 'thread-1', senderAddress: 'partner@example.test', text: '确认'),
    ]);
    expect(ignored!.status, isNot(MozeFollowUpStatus.fulfilled));

    // 3. Source offline -> status unknown (还无法核实), never fulfilled.
    final offlineEval = mozeEvaluateFollowUpCase(base, [
      MozeEvidenceEvent(id: 'e-off', kind: 'email', atMs: now - 1000, offline: true),
    ]);
    expect(offlineEval.status, MozeFollowUpStatus.unknown);
    expect(offlineEval.status, isNot(MozeFollowUpStatus.fulfilled));

    // 4. Verified external confirmation text from bound sender -> fulfilled.
    final confirmEv = MozeEvidenceEvent(
      id: 'e-confirm', kind: 'email', atMs: now - 100000,
      accountId: 'acct1', threadId: 'thread-1', senderAddress: 'partner@example.test',
      text: mozeIsExternalConfirmationText('已确认：合同已经签署并回传给您了，合同 PDF 已确认收到') ? '已确认收到合同 PDF，合同已确认签署' : '合同已确认',
    );
    // Use helper to pick a known confirmation phrase.
    var phrase = '合同已确认收到';
    for (final cand in ['已确认收到合同 PDF', '合同已确认，感谢', '已签署并确认收到合同', '确认收到合同 PDF，已盖章']) {
      if (mozeIsExternalConfirmationText(cand)) { phrase = cand; break; }
    }
    final realConfirm = MozeEvidenceEvent(
      id: 'e-confirm2', kind: 'email', atMs: now - 90000,
      accountId: 'acct1', threadId: 'thread-1', senderAddress: 'partner@example.test', text: phrase,
    );
    final afterConfirm = await store.applyFollowUpEvidence(ws, 'case_c1', [replyEv, realConfirm]);
    expect(afterConfirm!.status, MozeFollowUpStatus.fulfilled, reason: 'phrase=$phrase used ${confirmEv.id}');
    expect(afterConfirm.completionReason, isNotEmpty);
  });

  testWidgets('status labels show reply/newReply, fulfilled, unknown distinctly', (tester) async {
    late BuildContext ctx;
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('zh'),
      supportedLocales: const [Locale('en'), Locale('zh')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: Builder(builder: (c) {
        ctx = c;
        return const SizedBox();
      }),
    ));
    expect(mozeV070FollowUpStatusLabel(ctx, MozeFollowUpStatus.newReply), '有新回复 · 未兑现');
    expect(mozeV070FollowUpStatusLabel(ctx, MozeFollowUpStatus.fulfilled), '已完成');
    expect(mozeV070FollowUpStatusLabel(ctx, MozeFollowUpStatus.unknown), '还无法核实');
  });

  test('unified pending buckets and deduplicate reminder+draft+case+plan into single entry', () {
    final c1 = makeCase(id: 'case_draft9', status: MozeFollowUpStatus.newReply,
        category: MozeFollowUpCategory.waitingThem, title: '核对报价单', reminderId: 'rem-9');
    final c2 = makeCase(id: 'case_other', status: MozeFollowUpStatus.active,
        category: MozeFollowUpCategory.waitingThem, title: '供应商回函');
    final c3 = makeCase(id: 'case_dev', status: MozeFollowUpStatus.active,
        category: MozeFollowUpCategory.waitingDeviceOrRun, title: 'Mac 生成清单', account: null, thread: null);
    final c4 = makeCase(id: 'case_unk', status: MozeFollowUpStatus.unknown,
        category: MozeFollowUpCategory.waitingThem, title: '异地授权确认');
    final c5 = makeCase(id: 'case_snoozed', status: MozeFollowUpStatus.snoozed,
        category: MozeFollowUpCategory.waitingThem, title: '明天再想').copyWith(snoozeUntilMs: now + 999999999);

    final drafts = [
      MozeActionDraft(id: 'draft9', workspace: ws, rawText: '', receivedAtMs: now,
          tzOffsetMinutes: 540, title: '核对报价单', confirmed: false),
      MozeActionDraft(id: 'decided', workspace: ws, rawText: '', receivedAtMs: now,
          tzOffsetMinutes: 540, title: '已确认草案', confirmed: true),
    ];
    final ev = MozeScheduleEvent(
      id: 'ev_draft9', workspace: ws, title: '核对报价单',
      startAtMs: now + 3600000, endAtMs: now + 7200000,
      kind: MozeScheduleKind.fixed, movable: true, locked: false,
      reminders: [MozeScheduleReminder(id: 'rem-9', atMs: now + 1800000, kind: 'followup', label: '跟进')],
    );
    final plans = [
      MozeDelegationPlan(id: 'p-ok', workspace: ws, title: '核对报价单', initiatorDevice: 'phone', steps: const [], createdAtMs: now, status: 'running'),
      MozeDelegationPlan(id: 'p-need', workspace: ws, title: '回执丢失任务', initiatorDevice: 'phone', steps: const [], createdAtMs: now, status: 'needsVerify'),
      MozeDelegationPlan(id: 'p-wait', workspace: ws, title: '手机审批确认', initiatorDevice: 'phone', steps: const [], createdAtMs: now, status: 'awaitingUser'),
    ];

    final all = computeMozeUnifiedPending(
      drafts: drafts, cases: [c1, c2, c3, c4, c5], plans: plans, events: [ev], nowMs: now,
    );
    // c1 merges with draft9, event reminder rem-9, AND plan p-ok (same title '核对报价单').
    final merged = all.where((e) => e.title == '核对报价单');
    expect(merged.length, 1, reason: 'same item from reminder+draft+case+task counted once');
    expect(merged.single.sourceKinds.toSet(), {'followup', 'draft', 'reminder', 'plan'});
    // No duplicate counting for unconfirmed drafts vs followup stems.
    expect(all.length, 6, reason: 'merged 1 + supplier 1 + mac 1 + unknown 1 + needsVerify 1 + awaitingUser 1');

    final buckets = {for (final b in MozePendingBucket.values) b: filterMozePendingByBucket(all, b).length};
    expect(buckets[MozePendingBucket.recovery], greaterThanOrEqualTo(2));
    expect(buckets[MozePendingBucket.waitingOther], 1); // 供应商回函 only (snoozed excluded)
    expect(all.any((e) => e.title == '明天再想'), isFalse);
  });

  test('snooze presets respect locks and trigger conditions; status query disambiguates', () {
    final locked = mozeBuildSnoozeDecision(mode: MozeSnoozeMode.afternoon, nowMs: now, tzOffsetMinutes: 480, locked: true);
    expect(locked.allowed, isFalse);
    expect(locked.reason, contains('锁定'));

    // 09:00 local -> afternoon 14:00 local.
    final morningLocal = DateTime.utc(2026, 12, 23, 1, 0).millisecondsSinceEpoch; // 09:00 UTC+8
    final aft = mozeBuildSnoozeDecision(mode: MozeSnoozeMode.afternoon, nowMs: morningLocal, tzOffsetMinutes: 480);
    expect(aft.allowed, isTrue);
    final aftLocal = DateTime.fromMillisecondsSinceEpoch(aft.snoozeUntilMs! + 480 * 60000, isUtc: true);
    expect(aftLocal.hour, 14);

    final nextOpen = mozeBuildSnoozeDecision(mode: MozeSnoozeMode.nextOpen, nowMs: now, tzOffsetMinutes: 0);
    expect(mozeIsSnoozeDueNow(snoozeTag: nextOpen.snoozeTag, nowMs: now, appOpened: false), isFalse);
    expect(mozeIsSnoozeDueNow(snoozeTag: nextOpen.snoozeTag, nowMs: now, appOpened: true), isTrue);

    final devOnline = mozeBuildSnoozeDecision(mode: MozeSnoozeMode.deviceOnline, nowMs: now, tzOffsetMinutes: 0, deviceId: 'mac-1');
    expect(mozeIsSnoozeDueNow(snoozeTag: devOnline.snoozeTag, nowMs: now, onlineDeviceIds: {'mac-1'}), isTrue);
    expect(mozeIsSnoozeDueNow(snoozeTag: devOnline.snoozeTag, nowMs: now, onlineDeviceIds: {'mac-2'}), isFalse);

    final cases = [
      makeCase(id: 'c-a', status: MozeFollowUpStatus.newReply, category: MozeFollowUpCategory.waitingThem, title: '华东报价'),
      makeCase(id: 'c-b', status: MozeFollowUpStatus.fulfilled, category: MozeFollowUpCategory.waitingThem, title: '华南报价'),
    ];
    final ambiguous = answerMozeStatusQuery(query: '报价怎么样了', cases: cases, plans: const [], nowMs: now);
    expect(ambiguous.ambiguous, isTrue);
    expect(ambiguous.candidates.length, 2);

    final specific = answerMozeStatusQuery(query: '华东报价怎么样了', cases: cases, plans: const [], nowMs: now);
    expect(specific.ambiguous, isFalse);
    expect(specific.statusLabel, '收到回复（尚未兑现）');
    expect(specific.source, isNotEmpty);
  });
}
