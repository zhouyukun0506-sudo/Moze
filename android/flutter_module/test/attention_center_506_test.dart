import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/widgets/moze_attention_center.dart';
import 'package:openmausbot_flutter/widgets/moze_chat_inbox.dart';
import 'package:openmausbot_flutter/widgets/moze_delivery_status.dart';

String _en(String en, String zh) => en;
String _zh(String en, String zh) => zh;

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.tap(finder);
}

Widget _listApp(Widget child) =>
    MaterialApp(home: Scaffold(body: child));

Widget _app(Widget child, {double scale = 1, bool reduced = false}) =>
    MaterialApp(
      home: Scaffold(
        body: MediaQuery(
          data: MediaQueryData(
            textScaler: TextScaler.linear(scale),
            disableAnimations: reduced,
          ),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(12),
            child: child,
          ),
        ),
      ),
    );

MozeDeliveryEntry _entry(
  String id,
  MozeSendStatus status, {
  String workspace = 'local',
  String bot = 'bot',
  String thread = 't1',
  String? text,
  DateTime? at,
  String? reason,
  String? messageId,
}) =>
    MozeDeliveryEntry(
      sendId: id,
      workspace: workspace,
      botId: bot,
      groupId: '',
      threadId: thread,
      status: status,
      createdAt: at,
      text: text,
      reason: reason,
      messageId: messageId,
    );

Map<String, Object?> _approvalRow({
  String id = 'ask-1',
  String bot = 'bot',
  String thread = 't1',
  String requester = 'Atlas',
  String? capability = 'Shell command',
  String? scope = 'Run tests in project folder',
  int at = 1780000000000,
  int? expiresAt,
  bool unread = true,
  Map<String, Object?>? card,
  String kind = 'approval',
}) =>
    {
      'id': id,
      'kind': kind,
      'botId': bot,
      'threadId': thread,
      'fromName': requester,
      'title': 'Import project',
      'text': 'May I run npm test?',
      'at': at,
      'unread': unread,
      if (capability != null) 'capability': capability,
      if (scope != null) 'scope': scope,
      if (expiresAt != null) 'expiresAt': expiresAt,
      if (card != null) 'card': card,
    };

Map<String, Object?> _taskRow({
  String bot = 'bot',
  String thread = 't1',
  String title = 'Trip plan',
  String status = 'failed',
  int updated = 1780000100000,
  String? botName = 'Scout',
  bool unread = false,
}) =>
    {
      'botId': bot,
      'threadId': thread,
      'title': title,
      'botName': botName,
      'status': status,
      'updated': updated,
      'unread': unread,
    };

Map<String, Object?> _notice(String id, {String bot = 'bot', String thread = 't1', int at = 1780000100000, bool success = false, bool read = false}) => {
      'id': id,
      'botId': bot,
      'threadId': thread,
      'at': at,
      'success': success,
      'read': read,
    };

class _Store {
  final Map<String, Map<String, Object?>> widgetState = {};
  final List<String> savedKeys = [];

  Future<Object?> handle(MethodCall call) async {
    final args = call.arguments is Map
        ? Map<String, Object?>.from(call.arguments as Map)
        : <String, Object?>{};
    switch (call.method) {
      case 'getWidgetState':
        return widgetState[args['key']] ?? <String, Object?>{};
      case 'saveWidgetState':
        savedKeys.add('${args['key']}');
        widgetState[args['key'] as String] =
            Map<String, Object?>.from(args['state'] as Map);
        return args['state'];

      default:
        return null;
    }
  }
}

MozeAttentionController _controller(
  DateTime Function() clock, {
  String workspace = 'local',
  String deviceId = 'local',
  String deviceLabel = '',
  MethodChannel? channel,
}) =>
    MozeAttentionController(
      workspace: workspace,
      deviceId: deviceId,
      deviceLabel: deviceLabel,
      clock: clock,
      channel: channel,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  group('attention aggregation (09/10/11)', () {
    final now = DateTime(2026, 12, 18, 12, 0);

    test('fresh queued and running work never need attention', () {
      expect(
          mozeDeliveryNeedsAttention(
              _entry('q1', MozeSendStatus.queuedOnPhone,
                  at: now.subtract(const Duration(seconds: 20))),
              now),
          isFalse);
      expect(
          mozeDeliveryNeedsAttention(
              _entry('q2', MozeSendStatus.queuedOnPhone,
                  at: now.subtract(mozeDeliveryDueAfter)),
              now),
          isTrue);
      expect(
          mozeDeliveryNeedsAttention(
              _entry('q3', MozeSendStatus.queuedOnPhone, at: null), now),
          isTrue);
      expect(mozeDeliveryNeedsAttention(_entry('a', MozeSendStatus.awaitingConfirmation), now), isTrue);
      expect(mozeDeliveryNeedsAttention(_entry('f', MozeSendStatus.failed), now), isTrue);
      expect(mozeDeliveryNeedsAttention(_entry('d', MozeSendStatus.delivered), now), isFalse);

      final c = _controller(() => now);
      c.updateDeliveries([
        _entry('fresh', MozeSendStatus.queuedOnPhone,
            at: now.subtract(const Duration(seconds: 10)), text: 'normal queue'),
      ]);
      c.updateInbox(const {'needsYou': []});
      c.updateWorkbench(const {'tasks': [
        {'botId': 'bot', 'threadId': 't1', 'title': 'Busy', 'status': 'running', 'updated': 1},
        {'botId': 'bot', 'threadId': 't2', 'title': 'Done', 'status': 'done', 'updated': 2},
        {'botId': 'bot', 'threadId': 't3', 'title': 'Parked', 'status': 'parked', 'updated': 3},
      ], 'notices': [], 'reviews': []});
      expect(c.items(), isEmpty);
      expect(c.counts().items, 0);
      expect(c.hasStaleSources, isFalse);
      expect(c.showsAttention, isFalse);
      c.dispose();
    });

    test('one conversation appears once with two failed tasks and one pending message', () {
      final c = _controller(() => now);
      c.updateDeliveries([
        _entry('send-1', MozeSendStatus.awaitingConfirmation,
            thread: 'trip', text: 'Book the train', at: now.subtract(const Duration(minutes: 8))),
        // A duplicate send id and another workspace must not add rows.
        _entry('send-1', MozeSendStatus.awaitingConfirmation,
            thread: 'trip', text: 'Book the train', at: now.subtract(const Duration(minutes: 8))),
        _entry('other-ws', MozeSendStatus.failed, workspace: 'mac:other', thread: 'trip'),
      ]);
      c.updateInbox(const {'needsYou': []});
      final a = 'a' * 64;
      final b = 'b' * 64;
      c.updateWorkbench({
        'tasks': [
          _taskRow(thread: 'trip', title: 'Trip plan', status: 'failed', updated: 1780000100000),
        ],
        'notices': [
          _notice(a, thread: 'trip', at: 1780000100000),
          _notice(b, thread: 'trip', at: 1780000000000),
          _notice(b, thread: 'trip', at: 1780000000000), // duplicate event id
          _notice('c' * 64, thread: 'trip', at: 1780000200000, success: true), // success is not attention
          _notice('d' * 64, thread: 'trip', at: 1780000300000, read: true), // read notice is not pending
        ],
        'reviews': [],
      });
      final items = c.items();
      expect(items, hasLength(3));
      expect(items.every((item) => item.botId == 'bot' && item.threadId == 'trip'), isTrue);
      final convos = c.conversations();
      expect(convos, hasLength(1));
      final convo = convos.single;
      expect(convo.title, 'Trip plan');
      expect(convo.items, hasLength(3));
      expect(convo.messages, 1);
      expect(convo.tasks, 2);
      expect(convo.approvals, 0);
      expect(convo.pending, 3);
      expect(convo.unread, 0);
      final counts = c.counts();
      expect(counts.items, 3);
      expect(counts.conversations, 1);
      expect(counts.unread, 0);
      expect(counts.pending, 3);
      expect(counts.approvals, 0);
      expect(counts.messages, 1);
      expect(counts.tasks, 2);
      // Dedupe includes workspace + device + conversation + event id.
      final first = items.first;
      final otherDevice = mozeBuildAttentionItems(
        workspace: 'local',
        deviceId: 'mac-2',
        deviceLabel: 'Studio',
        deliveries: [],
        inboxNeedsYou: [_approvalRow(id: 'ask-1', thread: 'trip')],
        workbenchTasks: [],
        workbenchNotices: [],
        workbenchReviews: [],
        now: now,
      ).single;
      final sameInbox = mozeBuildAttentionItems(
        workspace: 'local',
        deviceId: 'local',
        deviceLabel: '',
        deliveries: [],
        inboxNeedsYou: [_approvalRow(id: 'ask-1', thread: 'trip')],
        workbenchTasks: [],
        workbenchNotices: [],
        workbenchReviews: [],
        now: now,
      ).single;
      expect(first.dedupeKey, isNot(contains('\u0000\u0000')));
      expect(otherDevice.dedupeKey, isNot(sameInbox.dedupeKey));
      expect(sameInbox.dedupeKey, contains('local\u0000local\u0000bot||trip\u0000approval:ask-1'));
      c.dispose();
    });

    test('approval items keep real requester, capability and scope; expired cannot approve', () {
      final row = _approvalRow(
        id: 'ask-9',
        requester: 'Atlas',
        capability: null,
        scope: null,
        at: now.subtract(const Duration(minutes: 4)).millisecondsSinceEpoch,
        card: {
          'requestId': 'req-9',
          'tool': 'shell',
          'subtitle': 'Run migration in production',
          'expiresAt': now.subtract(const Duration(minutes: 1)).millisecondsSinceEpoch,
        },
      );
      final open = _approvalRow(
        id: 'ask-10',
        thread: 't2',
        requester: 'Scout',
        capability: 'File write',
        scope: 'Draft notes',
        expiresAt: now.add(const Duration(minutes: 10)).millisecondsSinceEpoch,
      );
      final c = _controller(() => now);
      c.updateDeliveries(const []);
      c.updateInbox({'needsYou': [row, open]});
      c.updateWorkbench(const {'tasks': [], 'notices': [], 'reviews': []});
      final items = c.items();
      expect(items, hasLength(2));
      final expired = items.firstWhere((item) => item.requestId == 'req-9');
      expect(expired.kind, MozeAttentionKind.approval);
      expect(expired.requester, 'Atlas');
      expect(expired.capability, 'shell');
      expect(expired.scope, 'Run migration in production');
      expect(expired.expired, isTrue);
      expect(expired.snoozable, isFalse);
      expect(expired.messageId, 'ask-9');
      final live = items.firstWhere((item) => item.requestId == 'ask-10');
      expect(live.expired, isFalse);
      expect(live.requester, 'Scout');
      expect(mozeAttentionCapability(live, zh: false), 'File write');
      expect(mozeAttentionScope(live, zh: false), 'Draft notes');
      expect(mozeAttentionNextStep(expired, zh: true), contains('过期'));
      c.dispose();
    });

    test('workbench waiting tasks, draft reviews and task failures are classified', () {
      final c = _controller(() => now);
      c.updateDeliveries(const []);
      c.updateInbox(const {'needsYou': []});
      c.updateWorkbench({
        'tasks': [
          _taskRow(thread: 'wait', title: 'Deploy site', status: 'waiting', updated: 1000),
          _taskRow(thread: 'broken', title: 'Build report', status: 'interrupted', updated: 2000, botName: 'Atlas'),
          _taskRow(thread: 'ok', title: 'Fine', status: 'done', updated: 3000),
        ],
        'notices': [],
        'reviews': [
          {'botId': 'bot', 'threadId': 'review', 'expires': now.add(const Duration(minutes: 5)).millisecondsSinceEpoch, 'unknown': false},
          {'botId': 'bot', 'threadId': 'review-old', 'expires': now.subtract(const Duration(minutes: 5)).millisecondsSinceEpoch, 'unknown': true},
        ],
      });
      final items = c.items();
      expect(items.map((i) => i.reason).toSet(), {
        MozeAttentionReason.taskWaiting,
        MozeAttentionReason.taskInterrupted,
        MozeAttentionReason.approvalReview,
      });
      final waiting = items.firstWhere((i) => i.threadId == 'wait');
      expect(waiting.kind, MozeAttentionKind.approval);
      expect(mozeAttentionRequester(waiting, zh: false), 'Scout');
      expect(mozeAttentionCapability(waiting, zh: false), 'Task confirmation');
      expect(mozeAttentionScope(waiting, zh: false), 'Deploy site');
      final interrupted = items.firstWhere((i) => i.threadId == 'broken');
      expect(interrupted.kind, MozeAttentionKind.task);
      expect(interrupted.snoozable, isTrue);
      final reviewOld = items.firstWhere((i) => i.threadId == 'review-old');
      expect(reviewOld.expired, isTrue);
      expect(reviewOld.uncertain, isTrue);
      expect(mozeAttentionRequester(reviewOld, zh: true), '已配对手机');
      // A waiting task does not duplicate an inbox approval in the same thread.
      final c2 = _controller(() => now);
      c2.updateDeliveries(const []);
      c2.updateInbox({'needsYou': [_approvalRow(thread: 'wait')]});
      c2.updateWorkbench({
        'tasks': [_taskRow(thread: 'wait', title: 'Deploy site', status: 'waiting', updated: 1000)],
        'notices': [],
        'reviews': [],
      });
      expect(c2.items().where((i) => i.kind == MozeAttentionKind.approval), hasLength(1));
      c.dispose();
      c2.dispose();
    });
  });

  group('snooze (14)', () {
    test('local only: persists keys/timestamps, survives restart, handles clock changes and resolved items', () async {
      const channel = MethodChannel('test/attention_snooze');
      final store = _Store();
      messenger.setMockMethodCallHandler(channel, store.handle);
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      var now = DateTime(2026, 12, 18, 12, 0);
      final body = 'private body that must not be stored';
      final failed = _entry('fail-1', MozeSendStatus.failed,
          thread: 't1', text: body, at: now.subtract(const Duration(minutes: 3)), reason: 'refused');
      final delivering = _entry('await-1', MozeSendStatus.awaitingConfirmation,
          thread: 't2', text: 'other body', at: now.subtract(const Duration(minutes: 2)));

      final c = _controller(() => now, channel: channel);
      await c.ensureSnoozesLoaded();
      c.updateDeliveries([failed, delivering]);
      c.updateInbox(const {'needsYou': []});
      c.updateWorkbench({
        'tasks': [_taskRow(thread: 't3', title: 'Report', status: 'failed', updated: 5000)],
        'notices': [],
        'reviews': [],
      });
      expect(c.counts().items, 3);
      final items = c.items();
      final failedItem = items.firstWhere((i) => i.sendId == 'fail-1');
      final awaitingItem = items.firstWhere((i) => i.sendId == 'await-1');
      final taskItem = items.firstWhere((i) => i.threadId == 't3');
      expect(failedItem.snoozable, isTrue);
      expect(taskItem.snoozable, isTrue);
      expect(awaitingItem.snoozable, isFalse);

      // Non-deferrable items refuse snooze.
      await c.snooze(awaitingItem);
      expect(c.counts().snoozed, 0);
      expect(c.counts().items, 3);

      await c.snooze(failedItem);
      expect(c.counts().items, 2);
      expect(c.counts().snoozed, 1);
      expect(c.counts().pending, 2);
      expect(c.conversations().any((row) => row.items.any((i) => i.sendId == 'fail-1')), isFalse);
      expect(c.conversations(snoozedOnly: true).single.items.single.sendId, 'fail-1');
      expect(c.snoozedUntil(failedItem, at: now), now.add(mozeSnoozeDuration));

      // Persisted state contains no message bodies or titles.
      final saved = store.widgetState[mozeAttentionSnoozeKey]!;
      final encoded = saved.toString();
      expect(encoded, isNot(contains('private body')));
      expect(encoded, isNot(contains('other body')));
      expect(encoded, isNot(contains('Report')));
      final rows = (saved['items'] as Map).values.cast<Map>();
      expect(rows.single.keys.toSet(), {'until', 'duration'});

      // Still snoozed 30 minutes later.
      now = now.add(const Duration(minutes: 30));
      expect(c.counts().snoozed, 1);
      // Clock jumps forward past the snooze: the reminder comes back.
      now = now.add(const Duration(minutes: 45));
      expect(c.counts().snoozed, 0);
      expect(c.counts().items, 3);

      // Re-snooze, then simulate a backwards system clock. A snooze can never
      // be extended beyond its own duration by a clock rollback.
      final base = DateTime(2026, 12, 18, 15, 0);
      now = base;
      await c.snooze(failedItem);
      expect(c.counts().snoozed, 1);
      now = base.subtract(const Duration(hours: 3));
      expect(c.counts().snoozed, 0);
      expect(c.isSnoozed(failedItem, now.millisecondsSinceEpoch), isFalse);
      expect(c.counts().items, 3);
      now = base.add(const Duration(minutes: 10));
      expect(c.counts().snoozed, 1);
      c.dispose();

      // App restart: a new controller loads only the snooze records and the
      // persisted ledger (which never stores the body).
      final ledgerRecord = failed.toRecord();
      final reloaded = MozeDeliveryEntry.fromRecord(
          {...ledgerRecord, 'botId': 'bot', 'groupId': '', 'threadId': 't1'},
          'local', 'bot', '', 't1')!;
      expect(reloaded.text, isNull);
      final restarted = _controller(() => now, channel: channel);
      await restarted.ensureSnoozesLoaded();
      expect(restarted.snoozeLoaded, isTrue);
      restarted.updateDeliveries([reloaded, delivering]);
      restarted.updateInbox(const {'needsYou': []});
      restarted.updateWorkbench({
        'tasks': [_taskRow(thread: 't3', title: 'Report', status: 'failed', updated: 5000)],
        'notices': [],
        'reviews': [],
      });
      final restartedItems = restarted.items();
      expect(restartedItems.firstWhere((i) => i.sendId == 'fail-1').preview, isNull);
      expect(restarted.counts().snoozed, 1);
      expect(restarted.counts().items, 2);

      // Event resolved on the peer: re-read removes it and prunes its snooze.
      restarted.updateWorkbench(const {'tasks': [], 'notices': [], 'reviews': []});
      expect(restartedItems.where((i) => i.threadId == 't3'), hasLength(1));
      restarted.updateDeliveries([delivering]);
      final afterResolve = restarted.items();
      expect(afterResolve.any((i) => i.threadId == 't3'), isFalse);
      expect(restarted.counts().snoozed, 0);
      // Move the clock to when it was snoozed: the old item never returns.
      now = base.add(const Duration(minutes: 10));
      expect(restarted.items().any((i) => i.threadId == 't3'), isFalse);
      expect(restarted.counts().snoozed, 0);
      restarted.dispose();
    });
  });

  group('freshness and failure states (13)', () {
    test('re-read removes resolved items; old snapshots are replaced, failures keep stale data', () {
      final now = DateTime(2026, 12, 18, 12, 0);
      final c = _controller(() => now);
      c.updateDeliveries([
        _entry('f1', MozeSendStatus.failed, text: 'failed msg', at: now),
      ]);
      c.updateInbox({'needsYou': [_approvalRow(id: 'ask-1', at: now.millisecondsSinceEpoch)]});
      c.updateWorkbench({
        'tasks': [_taskRow(thread: 't1', status: 'failed', updated: 1000)],
        'notices': [],
        'reviews': [],
      });
      expect(c.items(), hasLength(3));
      expect(c.sourceStates().values.every((s) => s.status == MozeAttentionSourceStatus.ready), isTrue);

      // Peer resolved the approval and the task.
      c.updateInbox(const {'needsYou': []});
      c.updateWorkbench(const {'tasks': [], 'notices': [], 'reviews': []});
      expect(c.items().map((i) => i.kind), [MozeAttentionKind.message]);

      // A failed inbox re-read keeps the previous inbox list as stale and
      // never turns it into "all handled".
      final c2 = _controller(() => now);
      c2.updateDeliveries([
        _entry('f1', MozeSendStatus.failed, text: 'failed msg', at: now),
      ]);
      c2.updateInbox({'needsYou': [_approvalRow(id: 'ask-1', at: now.millisecondsSinceEpoch)]});
      c2.updateWorkbench({'tasks': [_taskRow(thread: 't1', status: 'failed', updated: 1000)], 'notices': [], 'reviews': []});
      expect(c2.items(), hasLength(3));
      c2.updateInbox(null, error: 'offline');
      expect(c2.sourceStates()[MozeAttentionSource.inbox]!.status, MozeAttentionSourceStatus.stale);
      expect(c2.sourceStates()[MozeAttentionSource.workbench]!.status, MozeAttentionSourceStatus.ready);
      expect(c2.items(), hasLength(3)); // other results kept, inbox row kept marked stale
      expect(c2.hasStaleSources, isTrue);
      // Successful re-read clears stale and drops the resolved approval.
      c2.updateInbox(const {'needsYou': []});
      expect(c2.sourceStates()[MozeAttentionSource.inbox]!.status, MozeAttentionSourceStatus.ready);
      expect(c2.items().where((i) => i.kind == MozeAttentionKind.approval), isEmpty);
      c2.dispose();

      // No stale snapshot persistence exists anywhere in the controller.
      c.dispose();
    });
  });

  group('MozeAttentionEntry widget', () {
    final ready = {
      MozeAttentionSource.messages: const MozeAttentionSourceState(status: MozeAttentionSourceStatus.ready),
      MozeAttentionSource.inbox: const MozeAttentionSourceState(status: MozeAttentionSourceStatus.ready),
      MozeAttentionSource.workbench: const MozeAttentionSourceState(status: MozeAttentionSourceStatus.ready),
    };

    testWidgets('hidden with zero layout cost when nothing needs attention', (tester) async {
      await tester.pumpWidget(_app(MozeAttentionEntry(
        text: _en,
        counts: MozeAttentionCounts.empty,
        sourceStates: ready,
        onOpen: () {},
      )));
      expect(find.byKey(const ValueKey('attention-entry')), findsNothing);
      expect(find.textContaining('needs you'), findsNothing);
    });

    testWidgets('shows separate unread / pending / approvals counts and opens', (tester) async {
      var opened = 0;
      const counts = MozeAttentionCounts(
        items: 4,
        conversations: 2,
        unread: 2,
        pending: 3,
        approvals: 1,
        messages: 1,
        tasks: 2,
        snoozed: 1,
      );
      await tester.pumpWidget(_app(MozeAttentionEntry(
        text: _en,
        counts: counts,
        sourceStates: ready,
        onOpen: () => opened++,
      )));
      expect(find.text('4 things need you'), findsOneWidget);
      expect(find.text('2 unread · 3 pending · 1 approvals · 1 snoozed'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('attention-entry')));
      expect(opened, 1);
      await tester.pumpWidget(_app(MozeAttentionEntry(
        text: _zh,
        counts: counts,
        sourceStates: ready,
        onOpen: () {},
      )));
      expect(find.text('4 件需要你处理'), findsOneWidget);
      expect(find.text('未读 2 · 待处理 3 · 待审批 1 · 已延后 1'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('failed source without items is shown as not updated, never as all handled', (tester) async {
      await tester.pumpWidget(_app(MozeAttentionEntry(
        text: _en,
        counts: MozeAttentionCounts.empty,
        sourceStates: {
          ...ready,
          MozeAttentionSource.workbench: const MozeAttentionSourceState(status: MozeAttentionSourceStatus.failed),
        },
        onOpen: () {},
      )));
      expect(find.text('Attention status not fully updated'), findsOneWidget);
      expect(find.textContaining('all handled'), findsNothing);
      expect(find.textContaining('did not respond'), findsOneWidget);
    });

    testWidgets('snoozed-only entry stays muted without a red dot', (tester) async {
      const counts = MozeAttentionCounts(
        items: 0,
        conversations: 0,
        unread: 0,
        pending: 0,
        approvals: 0,
        messages: 0,
        tasks: 0,
        snoozed: 2,
      );
      await tester.pumpWidget(_app(MozeAttentionEntry(
        text: _en,
        counts: counts,
        sourceStates: ready,
        onOpen: () {},
      )));
      expect(find.text('2 snoozed reminders'), findsOneWidget);
      expect(find.byIcon(Icons.snooze_outlined), findsOneWidget);
      expect(find.byIcon(Icons.notifications_active_outlined), findsNothing);
    });
  });

  group('MozeAttentionView widget (09/10/11/12/13)', () {
    late DateTime now;
    late MozeAttentionController controller;

    Map<String, Object?> fullSources() => {
          'tasks': [
            _taskRow(thread: 'trip', title: 'Trip plan', status: 'failed', updated: 1780000100000),
          ],
          'notices': [],
          'reviews': [],
        };

    void seed(MozeAttentionController c) {
      c.updateDeliveries([
        _entry('send-1', MozeSendStatus.awaitingConfirmation,
            thread: 'trip', text: 'Book the train', at: now.subtract(const Duration(minutes: 6))),
      ]);
      c.updateInbox({
        'needsYou': [
          _approvalRow(
            id: 'ask-1',
            thread: 'approval-thread',
            requester: 'Atlas',
            capability: 'Shell command',
            scope: 'Run tests in project folder',
            at: now.subtract(const Duration(minutes: 4)).millisecondsSinceEpoch,
            expiresAt: now.add(const Duration(minutes: 20)).millisecondsSinceEpoch,
          ),
          _approvalRow(
            id: 'ask-old',
            thread: 'old-thread',
            requester: 'Old bot',
            capability: 'Network access',
            scope: 'Old scope',
            at: now.subtract(const Duration(hours: 2)).millisecondsSinceEpoch,
            expiresAt: now.subtract(const Duration(minutes: 1)).millisecondsSinceEpoch,
          ),
        ],
      });
      c.updateWorkbench(fullSources());
    }

    setUp(() {
      now = DateTime(2026, 12, 18, 12, 0);
      controller = _controller(() => now);
    });

    tearDown(() => controller.dispose());

    testWidgets('counts and cause filters 全部/消息/授权/任务', (tester) async {
      seed(controller);
      final opened = <MozeAttentionItem>[];
      await tester.pumpWidget(_app(MozeAttentionView(
        controller: controller,
        text: _en,
        clock: () => now,
        onRetry: () {},
        onOpenItem: (item) async => opened.add(item),
        onOpenDevices: () {},
        onBackToChats: () {},
      )));
      expect(find.byKey(const ValueKey('attention-count-unread')), findsOneWidget);
      expect(find.byKey(const ValueKey('attention-count-pending')), findsOneWidget);
      expect(find.byKey(const ValueKey('attention-count-approvals')), findsOneWidget);
      expect(find.text('Unread 2'), findsOneWidget);
      expect(find.text('Pending 2'), findsOneWidget);
      expect(find.text('Approvals 2'), findsOneWidget);
      // One row per conversation: trip (message+task), approval-thread, old-thread.
      expect(find.text('Trip plan'), findsOneWidget);
      expect(find.byKey(const ValueKey('attention-conversation-bot||trip')), findsOneWidget);
      expect(find.text('All'), findsOneWidget);
      // Cause: Messages
      await _tap(tester, find.byKey(const ValueKey('attention-cause-message')));
      await tester.pumpAndSettle();
      expect(find.text('Message needs confirmation'), findsOneWidget);
      expect(find.text('Task failed'), findsNothing);
      expect(find.text('Approval needed'), findsNothing);
      // Cause: Approvals
      await _tap(tester, find.byKey(const ValueKey('attention-cause-approval')));
      await tester.pumpAndSettle();
      expect(find.text('Approval needed'), findsNWidgets(2));
      expect(find.text('Message needs confirmation'), findsNothing);
      // Cause: Tasks
      await _tap(tester, find.byKey(const ValueKey('attention-cause-task')));
      await tester.pumpAndSettle();
      expect(find.text('Task failed'), findsOneWidget);
      expect(find.text('Approval needed'), findsNothing);
      // Back to all
      await _tap(tester, find.byKey(const ValueKey('attention-cause-all')));
      await tester.pumpAndSettle();
      expect(find.text('Message needs confirmation'), findsOneWidget);
      expect(find.text('Task failed'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('approval shows requester/capability/scope, no approve buttons, expired disabled', (tester) async {
      seed(controller);
      final opened = <MozeAttentionItem>[];
      await tester.pumpWidget(_app(MozeAttentionView(
        controller: controller,
        text: _en,
        clock: () => now,
        onRetry: () {},
        onOpenItem: (item) async => opened.add(item),
        onOpenDevices: () {},
        onBackToChats: () {},
      )));
      await _tap(tester, find.byKey(const ValueKey('attention-cause-approval')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Requester: Atlas'), findsOneWidget);
      expect(find.textContaining('Capability: Shell command'), findsOneWidget);
      expect(find.textContaining('Scope: Run tests in project folder'), findsOneWidget);
      expect(find.textContaining('Requester: Old bot'), findsOneWidget);
      expect(find.text('Expired'), findsWidgets);
      // The attention center itself never offers approve/deny.
      expect(find.text('Approve'), findsNothing);
      expect(find.text('Deny'), findsNothing);
      // Expired item's action is disabled; tapping it never enters approval.
      final expired = controller.items().firstWhere((i) => i.requestId == 'ask-old');
      final expiredKey = mozeAttentionItemKey(expired);
      final expiredButton = tester.widget<FilledButton>(
          find.byKey(ValueKey('attention-open-$expiredKey')));
      expect(expiredButton.onPressed, isNull);
      await tester.tap(find.byKey(ValueKey('attention-open-$expiredKey')), warnIfMissed: false);
      await tester.pump();
      expect(opened, isEmpty);
      expect(find.byKey(ValueKey('attention-snooze-$expiredKey')), findsNothing);

      // Live approval only enters the existing flow with the original target.
      final live = controller.items().firstWhere((i) => i.requestId == 'ask-1');
      final liveKey = mozeAttentionItemKey(live);
      await _tap(tester, find.byKey(ValueKey('attention-open-$liveKey')));
      await tester.pumpAndSettle();
      expect(opened, hasLength(1));
      expect(opened.single.requestId, 'ask-1');
      expect(opened.single.messageId, 'ask-1');
      expect(opened.single.threadId, 'approval-thread');
      expect(tester.takeException(), isNull);
    });

    testWidgets('bilingual zh labels and 200% compact text have no overflow', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 680);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      seed(controller);
      await tester.pumpWidget(_app(
        MozeAttentionView(
          controller: controller,
          text: _zh,
          clock: () => now,
          onRetry: () {},
          onOpenItem: (_) async {},
          onOpenDevices: () {},
          onBackToChats: () {},
        ),
        scale: 2,
        reduced: true,
      ));
      expect(find.text('全部'), findsOneWidget);
      expect(find.text('消息'), findsOneWidget);
      expect(find.text('授权'), findsOneWidget);
      expect(find.text('任务'), findsOneWidget);
      expect(find.text('未读 2'), findsOneWidget);
      expect(find.text('待处理 2'), findsOneWidget);
      expect(find.text('待审批 2'), findsOneWidget);
      expect(find.textContaining('申请方: Atlas'), findsOneWidget);
      expect(find.textContaining('已过期'), findsWidgets);
      expect(tester.takeException(), isNull);
    });

    testWidgets('snooze controls only for deferrable failures; note explains in-app only', (tester) async {
      final c = controller;
      c.updateDeliveries([
        _entry('f1', MozeSendStatus.failed, thread: 'trip', text: 'Failed body', at: now),
        _entry('a1', MozeSendStatus.awaitingConfirmation, thread: 'trip', at: now),
      ]);
      c.updateInbox({'needsYou': [_approvalRow(id: 'ask-1', thread: 'other', at: now.millisecondsSinceEpoch)]});
      c.updateWorkbench(fullSources());
      await tester.pumpWidget(_app(MozeAttentionView(
        controller: c,
        text: _en,
        clock: () => now,
        onRetry: () {},
        onOpenItem: (_) async {},
        onOpenDevices: () {},
        onBackToChats: () {},
      )));
      final items = c.items();
      final failed = items.firstWhere((i) => i.sendId == 'f1');
      final awaiting = items.firstWhere((i) => i.sendId == 'a1');
      final approval = items.firstWhere((i) => i.kind == MozeAttentionKind.approval);
      final task = items.firstWhere((i) => i.kind == MozeAttentionKind.task);
      expect(find.byKey(ValueKey('attention-snooze-${mozeAttentionItemKey(failed)}')), findsOneWidget);
      expect(find.byKey(ValueKey('attention-snooze-${mozeAttentionItemKey(task)}')), findsOneWidget);
      expect(find.byKey(ValueKey('attention-snooze-${mozeAttentionItemKey(awaiting)}')), findsNothing);
      expect(find.byKey(ValueKey('attention-snooze-${mozeAttentionItemKey(approval)}')), findsNothing);
      expect(find.byKey(const ValueKey('attention-toggle-snoozed')), findsNothing);
      // The in-app-only limitation is stated before the person snoozes.
      expect(find.byKey(const ValueKey('attention-snooze-note')), findsOneWidget);
      expect(find.textContaining('no system notification'), findsWidgets);

      await _tap(tester, find.byKey(ValueKey('attention-snooze-${mozeAttentionItemKey(failed)}')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(c.counts().snoozed, 1);
      expect(find.byKey(const ValueKey('attention-toggle-snoozed')), findsOneWidget);
      expect(find.text('View snoozed (1)'), findsOneWidget);
      expect(find.byKey(const ValueKey('attention-snooze-note')), findsOneWidget);
      expect(find.textContaining('no system notification'), findsWidgets);
      // View snoozed: item is listed with cancel action.
      await _tap(tester, find.byKey(const ValueKey('attention-toggle-snoozed')));
      await tester.pumpAndSettle();
      expect(find.byKey(ValueKey('attention-item-${mozeAttentionItemKey(failed)}')), findsOneWidget);
      expect(find.byKey(ValueKey('attention-unsnooze-${mozeAttentionItemKey(failed)}')), findsOneWidget);
      expect(find.textContaining('Snoozed in this app until'), findsOneWidget);
      await _tap(tester, find.byKey(ValueKey('attention-unsnooze-${mozeAttentionItemKey(failed)}')));
      await tester.pumpAndSettle();
      expect(c.counts().snoozed, 0);
      expect(find.text('No snoozed reminders'), findsOneWidget);
      await _tap(tester, find.text('Back to active'));
      await tester.pumpAndSettle();
      expect(find.byKey(ValueKey('attention-item-${mozeAttentionItemKey(failed)}')), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(seconds: 3));
    });

    testWidgets('stale and failed sources keep other results and never claim all handled', (tester) async {
      var retries = 0;
      final c = controller;
      c.updateDeliveries([
        _entry('f1', MozeSendStatus.failed, thread: 'trip', text: 'Still here', at: now),
      ]);
      c.updateInbox(const {'needsYou': []});
      c.updateWorkbench(fullSources());
      c.updateInbox(null, error: 'offline');
      c.updateWorkbench(null, error: 'offline');
      await tester.pumpWidget(_app(MozeAttentionView(
        controller: c,
        text: _en,
        clock: () => now,
        onRetry: () => retries++,
        onOpenItem: (_) async {},
        onOpenDevices: () {},
        onBackToChats: () {},
      )));
      expect(find.text('Message not delivered'), findsOneWidget);
      expect(find.text('Task failed'), findsOneWidget);
      expect(find.textContaining('Approvals source not updated'), findsOneWidget);
      expect(find.textContaining('Tasks source not updated'), findsOneWidget);
      await _tap(
          tester,
          find.descendant(
            of: find.byKey(const ValueKey('attention-stale-inbox')),
            matching: find.byType(TextButton),
          ));
      expect(retries, 1);

      // Sources up to date but empty: honest empty state.
      final c2 = _controller(() => now);
      c2.updateDeliveries(const []);
      c2.updateInbox(const {'needsYou': []});
      c2.updateWorkbench(const {'tasks': [], 'notices': [], 'reviews': []});
      await tester.pumpWidget(_app(MozeAttentionView(
        controller: c2,
        text: _en,
        clock: () => now,
        onRetry: () {},
        onOpenItem: (_) async {},
        onOpenDevices: () {},
        onBackToChats: () {},
      )));
      expect(find.text('Nothing needs you right now'), findsOneWidget);

      // Loading/failed with zero items must not show the empty "all handled".
      c2.updateInbox(null, error: 'offline');
      await tester.pump();
      expect(find.text('Nothing needs you right now'), findsNothing);
      expect(find.text('Some sources could not be updated'), findsOneWidget);
      expect(find.textContaining('not a confirmation'), findsOneWidget);
      c2.dispose();
    });

    testWidgets('jump failure shows understandable deleted/offline/revoked state with paths back', (tester) async {
      var back = 0;
      var devices = 0;
      var retries = 0;
      var failure = const MozeAttentionUnavailable(MozeAttentionUnavailableReason.offline);
      seed(controller);
      await tester.pumpWidget(_app(MozeAttentionView(
        controller: controller,
        text: _en,
        clock: () => now,
        onRetry: () => retries++,
        onOpenItem: (_) async => throw failure,
        onOpenDevices: () => devices++,
        onBackToChats: () => back++,
      )));
      final message = controller.items().firstWhere((i) => i.kind == MozeAttentionKind.message);
      await _tap(tester, find.byKey(ValueKey('attention-open-${mozeAttentionItemKey(message)}')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('attention-open-issue')), findsOneWidget);
      expect(find.text('Workspace is offline'), findsOneWidget);
      await _tap(tester, find.byKey(const ValueKey('attention-issue-devices')));
      expect(devices, 1);
      await _tap(tester, find.byKey(const ValueKey('attention-issue-back')));
      await tester.pumpAndSettle();
      expect(back, 1);
      expect(find.byKey(const ValueKey('attention-open-issue')), findsNothing);

      failure = const MozeAttentionUnavailable(MozeAttentionUnavailableReason.deleted);
      await _tap(tester, find.byKey(ValueKey('attention-open-${mozeAttentionItemKey(message)}')));
      await tester.pumpAndSettle();
      expect(find.text('This item is no longer available'), findsOneWidget);
      await _tap(tester, find.byKey(const ValueKey('attention-issue-retry')));
      await tester.pumpAndSettle();
      expect(retries, 1);
      expect(find.byKey(const ValueKey('attention-open-issue')), findsNothing);

      failure = const MozeAttentionUnavailable(MozeAttentionUnavailableReason.revoked);
      await _tap(tester, find.byKey(ValueKey('attention-open-${mozeAttentionItemKey(message)}')));
      await tester.pumpAndSettle();
      expect(find.text('Access was revoked'), findsOneWidget);
      await _tap(tester, find.byKey(const ValueKey('attention-issue-back')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets('offline workspace banner has check-connection path', (tester) async {
      var devices = 0;
      seed(controller);
      await tester.pumpWidget(_app(MozeAttentionView(
        controller: controller,
        text: _en,
        clock: () => now,
        workspaceOffline: true,
        onRetry: () {},
        onOpenItem: (_) async {},
        onOpenDevices: () => devices++,
        onBackToChats: () {},
      )));
      expect(find.byKey(const ValueKey('attention-workspace-offline')), findsOneWidget);
      await _tap(tester, find.byKey(const ValueKey('attention-check-connection')));
      expect(devices, 1);
      expect(tester.takeException(), isNull);
    });

    test('open failure classification distinguishes deleted/offline/revoked', () {
      expect(
          mozeClassifyAttentionOpenFailure(
              PlatformException(code: 'workbench', message: 'No such conversation')),
          MozeAttentionUnavailableReason.deleted);
      expect(
          mozeClassifyAttentionOpenFailure(
              PlatformException(code: 'forbidden', message: '403 owner access revoked')),
          MozeAttentionUnavailableReason.revoked);
      expect(
          mozeClassifyAttentionOpenFailure(
              PlatformException(code: 'offline', message: 'Socket connection failed')),
          MozeAttentionUnavailableReason.offline);
      expect(
          mozeClassifyAttentionOpenFailure(const MozeAttentionUnavailable(
              MozeAttentionUnavailableReason.revoked)),
          MozeAttentionUnavailableReason.revoked);
    });
  });

  group('conversation list needs filter (09)', () {
    testWidgets('filter only appears when enabled and shows the needs view', (tester) async {
      final input = TextEditingController();
      addTearDown(input.dispose);
      var filter = 'all';
      Future<void> pump({required bool enabled}) => tester.pumpWidget(_listApp(StatefulBuilder(
            builder: (context, update) => MozeInboxList(
              text: _en,
              onRefresh: () async {},
              header: const [],
              search: input,
              query: input.text,
              onQuery: (_) => update(() {}),
              filter: filter,
              onFilter: (value) => update(() => filter = value),
              botsCount: 1,
              bots: const [],
              botHeader: const Text('Bots'),
              botBuilder: (_) => const SizedBox(),
              threads: const [],
              threadBuilder: (_) => const SizedBox(),
              loading: false,
              needsEnabled: enabled,
              needsLabel: 'Needs me (2)',
              needsView: const Text('ATTENTION VIEW'),
            ),
          )));

      await pump(enabled: false);
      expect(find.byKey(const ValueKey('mobile-filter-needs')), findsNothing);
      expect(find.text('ATTENTION VIEW'), findsNothing);

      await pump(enabled: true);
      expect(find.byKey(const ValueKey('mobile-filter-needs')), findsOneWidget);
      expect(find.text('Needs me (2)'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('mobile-filter-needs')));
      await tester.pumpAndSettle();
      expect(filter, 'needs');
      expect(find.text('ATTENTION VIEW'), findsOneWidget);
      // Search stays available and the needs view stays in the tree while searching.
      await tester.enterText(find.byType(TextField), 'trip');
      await tester.pump();
      expect(find.text('ATTENTION VIEW'), findsOneWidget);
      expect(find.text('No matching bots or conversations.'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });
}
