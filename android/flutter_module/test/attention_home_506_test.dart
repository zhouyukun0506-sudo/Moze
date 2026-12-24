import 'dart:async';
import 'dart:collection';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/core/moze_bridge.dart';
import 'package:openmausbot_flutter/main.dart'
    show FlutterChatPage, HomeShell, resetMozeDeliveryStateForTesting;
import 'package:openmausbot_flutter/widgets/moze_chat_inbox.dart';
import 'package:openmausbot_flutter/widgets/moze_delivery_status.dart';
import 'package:openmausbot_flutter/widgets/moze_whats_new.dart';
import 'package:openmausbot_flutter/workspace_scope.dart'
    show handleMozeLaunchMethodCall;

class _AttentionHost {
  String? activeId;
  bool macRunning = true;
  bool workbenchFails = false;
  final Map<String, Map<String, Object?>> widgetState = {};
  List<Map<String, Object?>> needsYou = [];
  List<Map<String, Object?>> workbenchTasks = [];
  List<Map<String, Object?>> workbenchNotices = [];
  List<Map<String, Object?>> workbenchReviews = [];
  Map<String, Object?>? surfaceError;
  List<Map<String, Object?>> threads = [];
  final Map<String, Map<String, Object?>> chatCards = {};
  final Queue<Future<Object?>> workbenchQueue = Queue<Future<Object?>>();
  final List<String> calls = [];
  final List<Map<String, Object?>> workbenchInputs = [];
  int workbenchCalls = 0;
  int inboxCalls = 0;

  Map<String, Object?> get workspace => activeId == null
      ? {'mode': 'local', 'id': null}
      : {'mode': 'mac', 'id': activeId, 'label': 'Office'};

  Map<String, Object?> _home() => {
        'activeWorkspace': workspace,
        'running': activeId == null ? true : macRunning,
        'loading': false,
        'error': null,
        'threads': threads,
        'bots': activeId == null
            ? [
                {'id': 'bot-1', 'name': 'Helper', 'threadId': 'thread-default'}
              ]
            : [
                {
                  'id': 'mac-bot',
                  'name': 'Mac assistant',
                  'threadId': 'thread-mac'
                }
              ],
      };

  Future<Object?> handle(MethodCall call) async {
    calls.add(call.method);
    final args = call.arguments is Map
        ? Map<String, Object?>.from(call.arguments as Map)
        : <String, Object?>{};
    switch (call.method) {
      case 'getLaunchTarget':
        return {'showWelcome': false};
      case 'getWidgetState':
        final raw = widgetState[args['key']];
        return raw == null
            ? <String, Object?>{}
            : Map<String, Object?>.from(raw);
      case 'saveWidgetState':
        widgetState[args['key'] as String] =
            Map<String, Object?>.from(args['state'] as Map);
        return args['state'];
      case 'getActiveWorkspace':
        return workspace;
      case 'getComputerConnections':
        return [
          {'id': 'mac-A', 'label': 'Office', 'state': 'connected', 'online': true}
        ];
      case 'getPrimaryCore':
        return null;
      case 'setActiveWorkspace':
        activeId = args['id'] as String?;
        return workspace;
      case 'getHomeSnapshot':
        return _home();
      case 'getSurfaceSnapshot':
        inboxCalls++;
        return {
          'activeWorkspace': workspace,
          'needsYou': needsYou,
          'activity': [],
          'conversations': [],
          'unreadCount': needsYou.where((row) => row['unread'] == true).length,
          'error': surfaceError?['error'],
        };
      case 'mozeWorkbench':
        workbenchCalls++;
        workbenchInputs.add(args);
        if (args['action'] == 'detail') {
          return {
            'noticeTurn': {
              'id': args['noticeId'],
              'message': 'm-run-42',
              'success': false,
            }
          };
        }
        if (args['action'] == 'list' && workbenchQueue.isNotEmpty) {
          return workbenchQueue.removeFirst();
        }
        if (args['action'] == 'list' && workbenchFails) {
          throw PlatformException(code: 'workbench', message: 'offline');
        }
        return {
          'tasks': workbenchTasks,
          'notices': workbenchNotices,
          'reviews': workbenchReviews,
        };
      case 'getChatSnapshot':
        final thread = '${args['threadId'] ?? 'thread-default'}';
        return {
          'ownerName': 'Helper',
          'botId': args['botId'] ?? 'bot-1',
          'groupId': '',
          'threadId': thread,
          'threads': [
            {'threadId': thread, 'title': 'Trip plan'}
          ],
          'messages': [
            {'id': 'm-orig', 'role': 'user', 'text': 'Book the train'},
            {'id': 'm-run-42', 'role': 'bot', 'text': 'Failed step'},
            for (final entry in chatCards.entries)
              {
                'id': entry.key,
                'role': 'bot',
                'kind': 'options',
                'card': entry.value,
              },
          ],
          'busy': false,
          'hasMore': false,
        };
      case 'getChatDraft':
      case 'getChatAttachmentsDraft':
      case 'getChatDraftThumbnail':
        return null;
      default:
        return null;
    }
  }
}

Future<void> _flush(WidgetTester tester, {int frames = 12}) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _pumpHome(WidgetTester tester, _AttentionHost host) async {
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(mozeFrontendChannel, host.handle);
  addTearDown(() {
    messenger.setMockMethodCallHandler(mozeFrontendChannel, null);
    MozeSnapshotCache.shared.clearAll();
  });
  await tester.binding.setSurfaceSize(const Size(390, 840));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(MaterialApp(
    home: HomeShell(
      onThemeChanged: (_) {},
      appearanceMode: 'dark',
      language: 'en',
      onLanguageChanged: (_) {},
    ),
  ));
  await _flush(tester);
}

Future<void> _resume(WidgetTester tester) async {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  await _flush(tester);
}

Map<String, Object?> _approval({
  String id = 'ask-1',
  String bot = 'bot-1',
  String thread = 'approval-thread',
  int at = 1790000000000,
  int? expiresAt,
}) =>
    {
      'id': id,
      'kind': 'approval',
      'botId': bot,
      'threadId': thread,
      'fromName': 'Atlas',
      'capability': 'Shell command',
      'scope': 'Run tests',
      'title': 'Approval',
      'text': 'May I run tests?',
      'at': at,
      'unread': true,
      if (expiresAt != null) 'expiresAt': expiresAt,
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    resetMozeDeliveryStateForTesting();
    MozeDeliveryLedger.resetForTesting();
  });

  testWidgets('needs me filter jumps to original message, preserves filter/search/scroll, and never clears records', (tester) async {
    final now = DateTime(2026, 12, 18, 12, 0);
    final nowMs = now.millisecondsSinceEpoch;
    final host = _AttentionHost();
    host.widgetState[mozeWhatsNewStorageKey] = {'v': 1, 'seenBuild': 506};
    host.widgetState[MozeDeliveryLedger.storageKeyFor('local')] = {
      'v': 1,
      'workspace': 'local',
      'entries': [
        {
          'sendId': 'send-1',
          'status': 'awaiting',
          'botId': 'bot-1',
          'groupId': '',
          'threadId': 'trip',
          'at': nowMs - 60000,
          'messageId': 'm-orig',
        }
      ],
    };
    host.threads = [
      {
        'threadId': 'trip',
        'botId': 'bot-1',
        'botName': 'Helper',
        'title': 'Trip plan',
        'unreadCount': 1,
        'updatedAt': nowMs - 60000,
      },
      for (var i = 0; i < 16; i++)
        {
          'threadId': 'filler-$i',
          'botId': 'bot-1',
          'botName': 'Helper',
          'title': 'Older conversation $i',
          'updatedAt': nowMs - 100000 - i * 1000,
        },
    ];
    host.needsYou = [_approval(at: nowMs - 30000, expiresAt: nowMs + 3600000)];
    host.workbenchTasks = [
      {
        'botId': 'bot-1',
        'threadId': 'trip',
        'title': 'Trip plan',
        'botName': 'Helper',
        'status': 'failed',
        'updated': nowMs - 5000,
      }
    ];
    await _pumpHome(tester, host);

    // Entry aggregates all three causes with separate counters.
    expect(find.byKey(const ValueKey('attention-entry')), findsOneWidget);
    expect(find.text('3 things need you'), findsOneWidget);
    expect(find.text('1 unread · 2 pending · 1 approvals'), findsOneWidget);
    expect(find.byKey(const ValueKey('mobile-filter-needs')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('attention-entry')));
    await _flush(tester, frames: 6);
    // Conversation list switched to the needs filter; entry is not repeated.
    expect(find.byKey(const ValueKey('attention-conversation-bot-1||trip')), findsOneWidget);
    expect(find.byKey(const ValueKey('attention-conversation-bot-1||approval-thread')), findsOneWidget);
    expect(find.byKey(const ValueKey('attention-entry')), findsNothing);
    expect(find.text('Message needs confirmation'), findsOneWidget);
    expect(find.text('Task failed'), findsOneWidget);
    expect(find.text('Approval needed'), findsOneWidget);

    // Cause filters inside the list view.
    await tester.tap(find.byKey(const ValueKey('attention-cause-approval')));
    await tester.pumpAndSettle();
    expect(find.text('Approval needed'), findsOneWidget);
    expect(find.text('Task failed'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('attention-cause-all')));
    await tester.pumpAndSettle();

    // Search stays in the list; only matching conversation remains.
    await tester.enterText(
        find.byKey(const ValueKey('mobile-chats-search')), 'Trip');
    await tester.pump();
    expect(find.text('Approval needed'), findsNothing);
    expect(find.text('Task failed'), findsOneWidget);
    expect(find.text('Message needs confirmation'), findsOneWidget);

    // Scroll down, then settle the item button in view and record the offset.
    final scrollable = find
        .descendant(
            of: find.byType(CustomScrollView),
            matching: find.byType(Scrollable))
        .first;
    double pixels() => tester.state<ScrollableState>(scrollable).position.pixels;
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -120));
    await tester.pump();
    final items = host.needsYou; // still present
    expect(items, hasLength(1));
    final messageTitle = find.text('Message needs confirmation');
    await tester.ensureVisible(messageTitle);
    await tester.pumpAndSettle();
    // Locate the real open button through its descendant relationship.
    final messageItemCard = find.ancestor(
      of: messageTitle,
      matching: find.byWidgetPredicate(
          (w) => w.key is ValueKey<String> && (w.key as ValueKey<String>).value.startsWith('attention-item-')),
    );
    final openButton = find.descendant(
        of: messageItemCard, matching: find.byType(FilledButton));
    final beforeScroll = pixels();
    await tester.tap(openButton);
    await _flush(tester, frames: 10);
    expect(find.byType(FlutterChatPage), findsOneWidget);
    final page = tester.widget<FlutterChatPage>(find.byType(FlutterChatPage));
    expect(page.botId, 'bot-1');
    expect(page.threadId, 'trip');
    expect(page.initialMessageId, 'm-orig');
    // Opening never approves, marks read or clears the failure record.
    for (final forbidden in [
      'respondChatCard',
      'readNotice',
      'markAllInboxRead',
      'markInboxRowRead',
      'dismissChatCard',
    ]) {
      expect(host.calls, isNot(contains(forbidden)));
    }
    final ledgerBefore = host.widgetState[MozeDeliveryLedger.storageKeyFor('local')]!;
    expect((ledgerBefore['entries'] as List).single['status'], 'awaiting');

    // Return: filter, search query and scroll position are all preserved.
    Navigator.of(tester.element(find.byType(FlutterChatPage))).pop();
    await _flush(tester, frames: 12);
    expect(find.byType(FlutterChatPage), findsNothing);
    expect(find.text('Task failed'), findsOneWidget);
    expect(find.text('Message needs confirmation'), findsOneWidget);
    final list = tester.widget<MozeInboxList>(find.byType(MozeInboxList));
    expect(list.query, 'Trip');
    expect(list.filter, 'needs');
    expect(pixels(), closeTo(beforeScroll, 0.5));
    // Failure records were not cleared by opening.
    final ledgerAfter = host.widgetState[MozeDeliveryLedger.storageKeyFor('local')]!;
    expect((ledgerAfter['entries'] as List).single['status'], 'awaiting');

    // Peer resolves approval + task; a re-read removes them while the local
    // awaiting message stays until its own receipt arrives.
    host.needsYou = [];
    host.workbenchTasks = [];
    await _resume(tester);
    await _flush(tester, frames: 8);
    expect(find.text('Task failed'), findsNothing);
    expect(find.text('Message needs confirmation'), findsOneWidget);
    expect(find.byKey(const ValueKey('attention-conversation-bot-1||approval-thread')), findsNothing);
    // Only stable snooze keys would be stored by this feature; no message body.
    for (final state in host.widgetState.values) {
      expect(state.toString(), isNot(contains('Book the train')));
      expect(state.toString(), isNot(contains('May I run tests')));
    }
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('late old snapshot cannot resurrect a resolved task after a newer empty read', (tester) async {
    final host = _AttentionHost();
    host.widgetState[mozeWhatsNewStorageKey] = {'v': 1, 'seenBuild': 506};
    host.workbenchTasks = [
      {
        'botId': 'bot-1',
        'threadId': 'trip',
        'title': 'Trip plan',
        'botName': 'Helper',
        'status': 'failed',
        'updated': 1790000000000,
      }
    ];
    await _pumpHome(tester, host);
    expect(find.text('1 thing needs you'), findsOneWidget);
    final initialWorkbenchCalls = host.workbenchCalls;

    final older = Completer<Object?>();
    final newer = Completer<Object?>();
    host.workbenchQueue.addAll([older.future, newer.future]);
    await _resume(tester);
    await _resume(tester);
    expect(host.workbenchCalls, initialWorkbenchCalls + 2);

    // Newer snapshot answers first: task resolved.
    newer.complete({'tasks': [], 'notices': [], 'reviews': []});
    await _flush(tester, frames: 8);
    expect(find.text('1 thing needs you'), findsNothing);
    // Older in-flight snapshot arrives late with the failed task: ignored.
    older.complete({
      'tasks': [
        {
          'botId': 'bot-1',
          'threadId': 'trip',
          'title': 'Trip plan',
          'botName': 'Helper',
          'status': 'failed',
          'updated': 1790000000000,
        }
      ],
      'notices': [],
      'reviews': [],
    });
    await _flush(tester, frames: 8);
    expect(find.text('1 thing needs you'), findsNothing);
    expect(find.byKey(const ValueKey('attention-entry')), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('failed task source keeps approval results and says tasks were not updated', (tester) async {
    final host = _AttentionHost();
    host.widgetState[mozeWhatsNewStorageKey] = {'v': 1, 'seenBuild': 506};
    host.needsYou = [_approval()];
    host.workbenchFails = true;
    await _pumpHome(tester, host);
    expect(find.text('1 thing needs you'), findsOneWidget);
    expect(find.text('1 unread · 0 pending · 1 approvals'), findsOneWidget);
    expect(find.textContaining('Some sources not updated'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('attention-entry')));
    await _flush(tester, frames: 6);
    expect(find.text('Approval needed'), findsOneWidget);
    expect(find.byKey(const ValueKey('attention-stale-workbench')), findsOneWidget);
    expect(find.textContaining('Tasks source unavailable'), findsOneWidget);
    expect(find.text('Nothing needs you right now'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('task notice jumps to the same run record message resolved from workbench detail', (tester) async {
    final host = _AttentionHost();
    host.widgetState[mozeWhatsNewStorageKey] = {'v': 1, 'seenBuild': 506};
    host.threads = [
      {
        'threadId': 'trip',
        'botId': 'bot-1',
        'botName': 'Helper',
        'title': 'Trip plan',
        'updatedAt': 1790000000000,
      }
    ];
    host.workbenchNotices = [
      {
        'id': 'a' * 64,
        'botId': 'bot-1',
        'threadId': 'trip',
        'at': 1790000000000,
        'success': false,
        'read': false,
      }
    ];
    await _pumpHome(tester, host);
    expect(find.text('1 thing needs you'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('attention-entry')));
    await _flush(tester, frames: 6);
    final open = find.byWidgetPredicate((w) =>
        w is FilledButton &&
        w.key is ValueKey<String> &&
        (w.key as ValueKey<String>).value.startsWith('attention-open-notice:'));
    expect(open, findsOneWidget);
    await tester.ensureVisible(open);
    await tester.pumpAndSettle();
    await tester.tap(open);
    await _flush(tester, frames: 12);
    // 507 item 08: a failed task notice opens the task run record (with the
    // exact notice turn), not merely a chat message.
    expect(find.text('Task details'), findsOneWidget);
    expect(find.byKey(const ValueKey('notice-exact-turn')), findsOneWidget);
    expect(
        host.workbenchInputs.any((input) =>
            input['action'] == 'detail' &&
            input['noticeId'] == 'a' * 64 &&
            input['threadId'] == 'trip'),
        isTrue);
    // The existing task notice -> exact chat message jump is still available
    // from the run record's Open chat action.
    await tester.ensureVisible(find.text('Open chat'));
    await tester.tap(find.text('Open chat'));
    await _flush(tester, frames: 12);
    expect(find.byType(FlutterChatPage), findsOneWidget);
    final page = tester.widget<FlutterChatPage>(find.byType(FlutterChatPage));
    expect(page.botId, 'bot-1');
    expect(page.threadId, 'trip');
    expect(page.initialMessageId, 'm-run-42');
    // No readNotice mutation was sent just by jumping.
    expect(
        host.workbenchInputs.any((input) => input['action'] == 'readNotice'),
        isFalse);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('offline remote workspace explains the state and provides a path back', (tester) async {
    final host = _AttentionHost()
      ..activeId = 'mac-A'
      ..needsYou = [
        _approval(
            id: 'ask-remote',
            bot: 'mac-bot',
            thread: 'rt',
            expiresAt: DateTime(2027, 1, 1).millisecondsSinceEpoch)
      ];
    host.widgetState[mozeWhatsNewStorageKey] = {'v': 1, 'seenBuild': 506};
    await _pumpHome(tester, host);
    expect(find.text('Mac assistant'), findsOneWidget);
    expect(find.byKey(const ValueKey('attention-entry')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('attention-entry')));
    await _flush(tester, frames: 6);
    expect(find.text('Approval needed'), findsOneWidget);

    // Remote workspace goes offline; home refresh notices the state.
    host.macRunning = false;
    await _resume(tester);
    await _flush(tester, frames: 8);
    expect(find.byKey(const ValueKey('attention-workspace-offline')), findsOneWidget);
    final open = find.byWidgetPredicate((w) =>
        w is FilledButton &&
        w.key is ValueKey<String> &&
        (w.key as ValueKey<String>).value.startsWith('attention-open-approval:'));
    await tester.ensureVisible(open);
    await tester.pumpAndSettle();
    await tester.tap(open);
    await _flush(tester, frames: 6);
    // No chat was opened in the wrong workspace; the view explains offline.
    expect(find.byType(FlutterChatPage), findsNothing);
    expect(find.byKey(const ValueKey('attention-open-issue')), findsOneWidget);
    expect(find.text('Workspace is offline'), findsWidgets);
    // Path back to the conversation list.
    final back = find.byKey(const ValueKey('attention-issue-back'));
    await tester.ensureVisible(back);
    await tester.pumpAndSettle();
    await tester.tap(back);
    await _flush(tester, frames: 6);
    expect(find.byKey(const ValueKey('attention-open-issue')), findsNothing);
    expect(find.text('Mac assistant'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('approval rows are enriched with the real card capability, scope and expiry', (tester) async {
    final host = _AttentionHost();
    host.widgetState[mozeWhatsNewStorageKey] = {'v': 1, 'seenBuild': 506};
    // Native inbox snapshots only expose requester + short text.
    host.needsYou = [
      {
        'id': 'ask-card',
        'kind': 'approval',
        'botId': 'bot-1',
        'threadId': 'card-thread',
        'fromName': 'Atlas',
        'text': 'Open internal billing page?',
        'at': 1790000000000,
        'unread': true,
      }
    ];
    host.chatCards['ask-card'] = {
      'requestId': 'req-card',
      'tool': 'browser.open',
      'subtitle': 'Open internal billing page in browser',
      'expired': false,
    };
    await _pumpHome(tester, host);
    await tester.tap(find.byKey(const ValueKey('attention-entry')));
    await _flush(tester, frames: 10);
    expect(find.text('Approval needed'), findsOneWidget);
    expect(find.textContaining('Requester: Atlas'), findsOneWidget);
    expect(find.textContaining('Capability: browser.open'), findsOneWidget);
    expect(find.textContaining('Scope: Open internal billing page in browser'),
        findsOneWidget);
    // The original approval flow is only entered on tap; nothing was approved.
    expect(host.calls, isNot(contains('respondChatCard')));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('normal queued and running work show no attention entry, filter or red dot', (tester) async {
    final host = _AttentionHost();
    host.widgetState[mozeWhatsNewStorageKey] = {'v': 1, 'seenBuild': 506};
    host.widgetState[MozeDeliveryLedger.storageKeyFor('local')] = {
      'v': 1,
      'workspace': 'local',
      'entries': [
        {
          'sendId': 'fresh-1',
          'status': 'queued',
          'botId': 'bot-1',
          'groupId': '',
          'threadId': 'trip',
          'at': DateTime.now().millisecondsSinceEpoch - 5000,
        }
      ],
    };
    host.threads = [
      {
        'threadId': 'trip',
        'botId': 'bot-1',
        'botName': 'Helper',
        'title': 'Trip plan',
        'busy': true,
        'updatedAt': DateTime.now().millisecondsSinceEpoch,
      }
    ];
    host.workbenchTasks = [
      {
        'botId': 'bot-1',
        'threadId': 'trip',
        'title': 'Trip plan',
        'botName': 'Helper',
        'status': 'running',
        'updated': DateTime.now().millisecondsSinceEpoch,
      }
    ];
    await _pumpHome(tester, host);
    expect(find.byKey(const ValueKey('attention-entry')), findsNothing);
    expect(find.byKey(const ValueKey('mobile-filter-needs')), findsNothing);
    expect(find.byIcon(Icons.notifications_active_outlined), findsNothing);
    expect(find.textContaining('things need you'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('notification jump opens the same message and returning keeps attention state', (tester) async {
    final host = _AttentionHost();
    final now = DateTime.now();
    host.widgetState[mozeWhatsNewStorageKey] = {'v': 1, 'seenBuild': 506};
    host.threads = [
      for (var i = 0; i < 14; i++)
        {
          'threadId': 't-$i',
          'botId': 'bot-1',
          'botName': 'Helper',
          'title': 'Conversation $i',
          'updatedAt': now.millisecondsSinceEpoch - i * 1000,
        }
    ];
    host.workbenchTasks = [
      {
        'botId': 'bot-1',
        'threadId': 't-0',
        'title': 'Conversation 0',
        'botName': 'Helper',
        'status': 'failed',
        'updated': now.millisecondsSinceEpoch,
      },
      {
        'botId': 'bot-1',
        'threadId': 't-1',
        'title': 'Conversation 1',
        'botName': 'Helper',
        'status': 'failed',
        'updated': now.millisecondsSinceEpoch - 1000,
      },
    ];
    await _pumpHome(tester, host);
    await tester.tap(find.byKey(const ValueKey('attention-entry')));
    await _flush(tester, frames: 6);
    await tester.enterText(
        find.byKey(const ValueKey('mobile-chats-search')), 'Conversation');
    await tester.pump();
    final scrollable = find
        .descendant(
            of: find.byType(CustomScrollView),
            matching: find.byType(Scrollable))
        .first;
    double pixels() => tester.state<ScrollableState>(scrollable).position.pixels;
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -60));
    await tester.pump();
    final beforeScroll = pixels();

    // Bring the app to foreground with a notification event targeting the chat.
    const event = {
      'eventId': 'evt-att-1',
      'botId': 'bot-1',
      'threadId': 't-1',
      'messageId': 'm-run-42',
    };
    host.widgetState[mozeWhatsNewStorageKey] = {'v': 1, 'seenBuild': 506};
    handleMozeLaunchMethodCall(const MethodCall('launchTargetChanged', event));
    await _flush(tester, frames: 12);
    expect(find.byType(FlutterChatPage), findsOneWidget);
    final page = tester.widget<FlutterChatPage>(find.byType(FlutterChatPage));
    expect(page.botId, 'bot-1');
    expect(page.threadId, 't-1');
    expect(page.initialMessageId, 'm-run-42');

    Navigator.of(tester.element(find.byType(FlutterChatPage))).pop();
    await _flush(tester, frames: 12);
    expect(find.byType(FlutterChatPage), findsNothing);
    final list = tester.widget<MozeInboxList>(find.byType(MozeInboxList));
    expect(list.filter, 'needs');
    expect(list.query, 'Conversation');
    expect(pixels(), closeTo(beforeScroll, 0.5));
    expect(find.text('Task failed'), findsWidgets);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('509 burst of resumed callbacks shares one deferred home refresh',
      (tester) async {
    final host = _AttentionHost();
    await _pumpHome(tester, host);
    await _flush(tester);
    final before = host.calls.where((call) => call == 'getHomeSnapshot').length;

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await _flush(tester, frames: 12);
    final after = host.calls.where((call) => call == 'getHomeSnapshot').length;
    expect(after - before, 1,
        reason: 'one real foreground transition must not fan out a refresh burst');

    // A later genuine transition still produces its own batch.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await _flush(tester, frames: 12);
    expect(host.calls.where((call) => call == 'getHomeSnapshot').length - after, 1);
    expect(tester.takeException(), isNull);
  });
}
