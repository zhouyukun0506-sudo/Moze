import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/features/v060/v060.dart';
import 'package:openmausbot_flutter/workspace_scope.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.openmausbot.android/frontend');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() {
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'scheduleFollowUpReminder') {
        return {'granted': false, 'reason': 'permission_denied'};
      }
      return {'ok': true};
    });
  });

  tearDown(() {
    MozeFollowUpReminderStore.shared.resetForTest();
    messenger.setMockMethodCallHandler(channel, null);
  });

  test('Reminder buckets, strict reply reconciliation & MozeLaunchTarget parsing',
      () async {
    final store = MozeFollowUpReminderStore.shared;
    final now = DateTime(2026, 12, 19, 10, 0);

    final overdue = await store.createReminder(
      workspace: 'local',
      deviceId: 'local',
      targetKind: MozeReminderTargetKind.message,
      source: const MozeSourceRef(
        workspace: 'local',
        botId: 'bot_1',
        threadId: 't_1',
        messageId: 'm_old',
      ),
      title: 'Check failed run A',
      dueAtMs: now.subtract(const Duration(minutes: 10)).millisecondsSinceEpoch,
      cancelIfReplied: true,
    );
    await store.createReminder(
      workspace: 'local',
      deviceId: 'local',
      targetKind: MozeReminderTargetKind.routineRun,
      source: const MozeSourceRef(
        workspace: 'local',
        botId: 'bot_1',
        threadId: 't_2',
        runId: 'run_B',
      ),
      title: 'Future review',
      dueAtMs: now.add(const Duration(days: 2)).millisecondsSinceEpoch,
    );

    expect(store.systemNotificationGranted, isFalse);
    expect(store.dueAttentionItems(now: now).map((r) => r.reminderId),
        [overdue.reminderId]);
    expect(store.pendingInBucket(MozeReminderBucket.upcoming, now: now).length, 1);

    // User's own message or non-terminal / automated messages must NOT cancel reminder.
    await store.reconcileReplies(
      workspace: 'local',
      threadId: 't_1',
      settledThreadMessages: [
        {
          'id': 'm_user_note',
          'kind': 'text',
          'role': 'user',
          'at': overdue.createdAtMs + 1000,
        },
        {
          'id': 'm_pending',
          'kind': 'text',
          'role': 'bot',
          'turnId': 'turn_1',
          'turnTerminal': false,
          'at': now.millisecondsSinceEpoch,
        },
        {
          'id': 'm_auto',
          'kind': 'text',
          'role': 'bot',
          'automated': true,
          'at': now.millisecondsSinceEpoch,
        },
      ],
    );
    expect(store.byId(overdue.reminderId)?.status, MozeReminderStatus.pending);

    // Real settled bot reply after createdAt cancels reminder.
    await store.reconcileReplies(
      workspace: 'local',
      threadId: 't_1',
      settledThreadMessages: [
        {
          'id': 'm_settled',
          'kind': 'text',
          'role': 'bot',
          'turnTerminal': true,
          'at': overdue.createdAtMs + 5000,
        },
      ],
    );
    expect(store.byId(overdue.reminderId)?.status, MozeReminderStatus.cancelled);

    final launch = MozeLaunchTarget.parse({
      'workspace': 'local',
      'botId': 'bot_1',
      'threadId': 't_1',
      'runId': 'run_A',
      'reminderId': overdue.reminderId,
      'docId': 'doc_1',
      'docVersionId': 'v2',
      'fromNotification': true,
    });
    expect(launch, isNotNull);
    expect(launch!.reminderId, overdue.reminderId);
    expect(launch.docId, 'doc_1');
    expect(launch.docVersionId, 'v2');
    expect(launch.runId, 'run_A');
  });

  testWidgets('MozeReminderArrivalBadge and MozeReminderListSection render',
      (tester) async {
    final store = MozeFollowUpReminderStore.shared;
    final rem = await store.createReminder(
      workspace: 'local',
      deviceId: 'local',
      targetKind: MozeReminderTargetKind.message,
      source: const MozeSourceRef(
        workspace: 'local',
        botId: 'bot_1',
        threadId: 't_1',
        messageId: 'm_1',
      ),
      title: 'Follow up run A',
      dueAtMs: DateTime.now()
          .subtract(const Duration(minutes: 5))
          .millisecondsSinceEpoch,
    );
    var dismissed = false;

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Column(
          children: [
            MozeReminderArrivalBadge(
              reminder: rem,
              onComplete: () {},
              onSnoozeOneHour: () {},
              onDismiss: () => dismissed = true,
            ),
            MozeReminderListSection(
              store: store,
              onOpenReminder: (_) {},
            ),
          ],
        ),
      ),
    ));

    expect(find.text('Arrived from reminder'), findsOneWidget);
    expect(find.text('Due now'), findsOneWidget);
    await tester.tap(find.byTooltip('Dismiss'));
    await tester.pump();
    expect(dismissed, isTrue);
  });
}
