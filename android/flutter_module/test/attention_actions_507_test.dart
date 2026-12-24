import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/core/moze_bridge.dart';
import 'package:openmausbot_flutter/handoff_history.dart';
import 'package:openmausbot_flutter/main.dart' show HomeShell;
import 'package:openmausbot_flutter/widgets/moze_whats_new.dart';
import 'package:openmausbot_flutter/widgets/moze_attention_center.dart';
import 'package:openmausbot_flutter/widgets/moze_delivery_status.dart';
import 'package:openmausbot_flutter/widgets/moze_workspace_verify.dart';

String _en(String en, String zh) => en;
String _zh(String en, String zh) => zh;

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.tap(finder);
}

Widget _app(Widget child, {double scale = 1}) => MaterialApp(
      home: Scaffold(
        body: MediaQuery(
          data: MediaQueryData(textScaler: TextScaler.linear(scale)),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(12),
            child: child,
          ),
        ),
      ),
    );

MozeDeliveryEntry _entry(String id,
        {String thread = 't-1',
        MozeSendStatus status = MozeSendStatus.awaitingConfirmation,
        String? text}) =>
    MozeDeliveryEntry(
      sendId: id,
      workspace: 'local',
      botId: 'b',
      groupId: '',
      threadId: thread,
      status: status,
      text: text,
    );

MozePendingHandoff _pending(String id,
        {String name = 'report.pdf', String workspace = 'local'}) =>
    MozePendingHandoff(
      id: id,
      direction: MozeHandoffDirection.phoneToMac,
      workspace: workspace,
      deviceId: 'mac-1',
      deviceLabel: 'Office Mac',
      requestedName: name,
      size: 12,
      atMs: 1700000000000,
    );

/// Fake host that records every channel method and refuses anything except the
/// three read-only verification methods. Any attempted write is test failure.
class _VerifyHost {
  static const allowed = {
    'verifyChatSend',
    'recoverChatAnswer',
    'verifyHandoffTransfer',
  };
  final calls = <Map<String, Object?>>[];
  final forbidden = <String>[];
  Completer<void>? gate;

  Future<Object?> handle(MethodCall call) async {
    final args = call.arguments is Map
        ? Map<String, Object?>.from(call.arguments as Map)
        : <String, Object?>{};
    calls.add({'method': call.method, ...args});
    if (!allowed.contains(call.method)) {
      forbidden.add(call.method);
      throw PlatformException(code: 'forbidden_write', message: call.method);
    }
    if (gate != null) await gate!.future;
    switch (call.method) {
      case 'verifyChatSend':
        final sendId = '${args['sendId']}';
        if (sendId == 'send-1') {
          return {
            'ok': true,
            'threadId': args['threadId'],
            'state': 'confirmed',
            'messageId': 'm-1',
          };
        }
        return {'ok': true, 'threadId': args['threadId'], 'state': 'absent'};
      case 'recoverChatAnswer':
        final sendId = '${args['sendId']}';
        if (sendId == 'send-1') {
          return {
            'ok': true,
            'verified': true,
            'threadId': args['threadId'],
            'state': 'completed',
            'reason': 'terminal_ok',
            'runId': 'run-1',
          };
        }
        return {
          'ok': true,
          'verified': true,
          'threadId': args['threadId'],
          'state': 'interrupted',
          'reason': 'failed_turn',
          'runId': 'run-2',
        };
      case 'verifyHandoffTransfer':
        final id = '${args['transferId']}';
        if (id == 'tx_found') {
          return {'status': 'found', 'name': 'report.pdf', 'size': 12};
        }
        return {'status': 'not_found'};
    }
    return null;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('item 29: next item in the current attention filter', () {
    final now = DateTime(2026, 12, 18, 12);
    final base = now.millisecondsSinceEpoch;

    MozeAttentionController seeded() {
      final controller = MozeAttentionController(
        workspace: 'local',
        deviceId: 'local',
        deviceLabel: '',
        clock: () => now,
      );
      controller.updateWorkbench({
        'tasks': [
          {
            'botId': 'b',
            'threadId': 't1',
            'title': 'Task A',
            'status': 'failed',
            'updated': base - 1000,
          },
          {
            'botId': 'b',
            'threadId': 't2',
            'title': 'Task B',
            'status': 'failed',
            'updated': base - 2000,
          },
          {
            'botId': 'b',
            'threadId': 't3',
            'title': 'Approve C',
            'status': 'waiting',
            'updated': base - 3000,
          },
        ],
        'notices': [],
        'reviews': [],
      });
      controller.updateDeliveries(const []);
      controller.updateInbox({'needsYou': []});
      return controller;
    }

    testWidgets(
        'resolving a task in the filter offers a one-tap next item; last item gives short feedback',
        (tester) async {
      final controller = seeded();
      final opened = <MozeAttentionItem>[];
      late StateSetter setOuter;
      await tester.pumpWidget(_app(StatefulBuilder(builder: (context, update) {
        setOuter = update;
        return MozeAttentionView(
          controller: controller,
          text: _en,
          clock: () => now,
          onRetry: () {},
          onOpenDevices: () {},
          onBackToChats: () {},
          onOpenItem: (item) async {
            opened.add(item);
            // Resolve the opened item elsewhere: it leaves the active list.
            final remaining = controller
                .items(at: now)
                .where((row) => row.threadId != item.threadId)
                .map((row) => {
                      'botId': row.botId,
                      'threadId': row.threadId,
                      'title': row.conversationTitle,
                      'status': row.taskStatus ?? 'failed',
                      'updated': row.at?.millisecondsSinceEpoch,
                    })
                .toList();
            controller.updateWorkbench({
              'tasks': remaining,
              'notices': [],
              'reviews': [],
            });
            update(() {});
          },
        );
      })));
      await tester.pumpAndSettle();
      // Filter to Tasks only.
      await _tap(tester, find.byKey(const ValueKey('attention-cause-task')));
      await tester.pumpAndSettle();
      expect(find.text('Task failed'), findsNWidgets(2));
      final visible = controller
          .conversations(cause: MozeAttentionKind.task, at: now)
          .expand((c) => c.items)
          .toList();
      expect(visible.map((i) => i.threadId), ['t1', 't2']);
      final keyA = mozeAttentionItemKey(visible[0]);
      await _tap(tester, find.byKey(ValueKey('attention-open-$keyA')));
      await tester.pumpAndSettle();
      expect(opened.map((i) => i.threadId), ['t1']);
      // Filter still Tasks, approval C stays hidden, next points to Task B.
      expect(find.byKey(const ValueKey('attention-next-bar')), findsOneWidget);
      expect(find.textContaining('Next in this filter'), findsOneWidget);
      expect(find.text('Task failed'), findsOneWidget);
      await _tap(tester, find.byKey(const ValueKey('attention-next-item')));
      await tester.pumpAndSettle();
      expect(opened.map((i) => i.threadId), ['t1', 't2']);
      // Last item finished: short feedback, filter unchanged, no approval shown.
      expect(find.byKey(const ValueKey('attention-next-item')), findsNothing);
      expect(
          tester
              .widget<Text>(
                  find.byKey(const ValueKey('attention-next-feedback')))
              .data,
          'No next item in this filter.');
      expect(find.text('Approve C'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'read-only viewing skips the same row; snooze and approval stay independent',
        (tester) async {
      final controller = seeded();
      final opened = <MozeAttentionItem>[];
      await tester.pumpWidget(_app(MozeAttentionView(
        controller: controller,
        text: _en,
        clock: () => now,
        onRetry: () {},
        onOpenDevices: () {},
        onBackToChats: () {},
        onOpenItem: (item) async => opened.add(item),
      )));
      await tester.pumpAndSettle();
      await _tap(tester, find.byKey(const ValueKey('attention-cause-task')));
      await tester.pumpAndSettle();
      final tasks = controller
          .conversations(cause: MozeAttentionKind.task, at: now)
          .expand((c) => c.items)
          .toList();
      final keyA = mozeAttentionItemKey(tasks[0]);
      // Snooze A: no open call, no approval, A hides from the active list.
      await _tap(tester, find.byKey(ValueKey('attention-snooze-$keyA')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(opened, isEmpty);
      expect(controller.counts(at: now).snoozed, 1);
      expect(
          controller.items(at: now).any((i) =>
              i.threadId == 't1' &&
              controller.isSnoozed(i, now.millisecondsSinceEpoch)),
          isTrue);
      // Open the remaining visible task B. Because A is snoozed, no next item.
      final keyB = mozeAttentionItemKey(tasks[1]);
      await _tap(tester, find.byKey(ValueKey('attention-open-$keyB')));
      await tester.pumpAndSettle();
      expect(opened.map((i) => i.threadId), ['t2']);
      expect(find.byKey(const ValueKey('attention-next-feedback')),
          findsOneWidget);
      // Opening approval C from the approvals filter does not approve it.
      await _tap(
          tester, find.byKey(const ValueKey('attention-cause-approval')));
      await tester.pumpAndSettle();
      final approval = controller
          .conversations(cause: MozeAttentionKind.approval, at: now)
          .expand((c) => c.items)
          .single;
      await _tap(
          tester,
          find.byKey(
              ValueKey('attention-open-${mozeAttentionItemKey(approval)}')));
      await tester.pumpAndSettle();
      expect(opened.map((i) => i.threadId), ['t2', 't3']);
      expect(controller.counts(at: now).approvals, 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'last item with unverified sources says they are still unverified',
        (tester) async {
      final controller = seeded();
      // Inbox source failed: stale/unverified while the task source is ready.
      controller.updateInbox(null, error: 'offline');
      await tester.pumpWidget(_app(MozeAttentionView(
        controller: controller,
        text: _en,
        clock: () => now,
        workspaceOffline: true,
        onRetry: () {},
        onOpenDevices: () {},
        onBackToChats: () {},
        onOpenItem: (_) async {},
      )));
      await tester.pumpAndSettle();
      await _tap(tester, find.byKey(const ValueKey('attention-cause-task')));
      await tester.pumpAndSettle();
      final first = controller
          .conversations(cause: MozeAttentionKind.task, at: now)
          .expand((c) => c.items)
          .first;
      await _tap(
          tester,
          find.byKey(
              ValueKey('attention-open-${mozeAttentionItemKey(first)}')));
      await tester.pumpAndSettle();
      // First is not last, next still offered. Resolve both to reach the last.
      final next = find.byKey(const ValueKey('attention-next-item'));
      expect(next, findsOneWidget);
      await _tap(tester, next);
      await tester.pumpAndSettle();
      // After opening the last visible task, feedback mentions unverified sources.
      final last = controller
          .conversations(cause: MozeAttentionKind.task, at: now)
          .expand((c) => c.items)
          .last;
      await _tap(tester,
          find.byKey(ValueKey('attention-open-${mozeAttentionItemKey(last)}')));
      await tester.pumpAndSettle();
      final feedback = tester
          .widget<Text>(find.byKey(const ValueKey('attention-next-feedback')));
      expect(feedback.data, contains('still unverified'));
      expect(feedback.data, contains('does not mean everything is handled'));
      expect(tester.takeException(), isNull);
    });

    testWidgets('offline banner and pending entry offer Verify this workspace',
        (tester) async {
      final controller = seeded();
      var verified = 0;
      await tester.pumpWidget(_app(MozeAttentionView(
        controller: controller,
        text: _zh,
        clock: () => now,
        workspaceOffline: true,
        onVerifyWorkspace: () => verified++,
        onRetry: () {},
        onOpenDevices: () {},
        onBackToChats: () {},
        onOpenItem: (_) async {},
      )));
      await tester.pumpAndSettle();
      await _tap(
          tester, find.byKey(const ValueKey('attention-verify-workspace')));
      expect(verified, 1);
      expect(find.text('核对当前工作区'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets(
      'home pending entry Verify this workspace opens the read-only sheet and never writes',
      (tester) async {
    MozeDeliveryLedger.resetForTesting();
    MozeHandoffLedger.resetForTesting();
    addTearDown(() {
      MozeDeliveryLedger.resetForTesting();
      MozeHandoffLedger.resetForTesting();
    });
    final methods = <String>[];
    final forbidden = <String>[];
    final writes = {
      'sendChatMessage',
      'steerQueuedChatMessage',
      'continueChatAnswer',
      'recoverChatAnswerWrite',
      'uploadDesktopFile',
      'mozeStopRun',
      'mozeContinueRun',
      'consumeLaunchTarget',
    };
    final widgetState = <String, Map<String, Object?>>{
      mozeWhatsNewStorageKey: {'v': 1, 'seenBuild': 506},
      MozeDeliveryLedger.storageKeyFor('local'): {
        'v': 1,
        'workspace': 'local',
        'entries': [
          {
            'sendId': 'send-1',
            'status': 'awaiting',
            'botId': 'bot-1',
            'groupId': '',
            'threadId': 't-1',
            'at': DateTime.now().millisecondsSinceEpoch - 60000,
          }
        ],
      },
      mozeHandoffStorageKey: {'v': 1, 'records': [], 'pending': []},
    };
    Future<Object?> handle(MethodCall call) async {
      final args = call.arguments is Map
          ? Map<String, Object?>.from(call.arguments as Map)
          : <String, Object?>{};
      methods.add(call.method);
      if (writes.contains(call.method) ||
          (call.method == 'mozeWorkbench' &&
              const {
                'retryRun',
                'watch',
                'policy',
                'readNotice',
                'draftPropose',
                'draftDecision',
                'draftReconcile'
              }.contains(args['action']))) {
        forbidden.add('${call.method}:${args['action'] ?? ''}');
      }
      switch (call.method) {
        case 'getLaunchTarget':
          return {'showWelcome': false};
        case 'getWidgetState':
          return widgetState['${args['key']}'] ?? <String, Object?>{};
        case 'getActiveWorkspace':
          return {'mode': 'local', 'id': null};
        case 'getComputerConnections':
          return <Object?>[];
        case 'getPrimaryCore':
          return null;
        case 'getHomeSnapshot':
          return {
            'activeWorkspace': {'mode': 'local', 'id': null},
            'running': true,
            'loading': false,
            'error': null,
            'threads': <Object?>[],
            'bots': [
              {'id': 'bot-1', 'name': 'Helper', 'threadId': 't-default'}
            ],
          };
        case 'getSurfaceSnapshot':
          return {
            'activeWorkspace': {'mode': 'local', 'id': null},
            'needsYou': <Object?>[],
            'activity': <Object?>[],
            'conversations': <Object?>[],
            'unreadCount': 0,
            'error': null,
          };
        case 'mozeWorkbench':
          if (args['action'] == 'list') {
            return {
              'revision': 1,
              'bots': [
                {'id': 'bot-1', 'name': 'Helper', 'projects': <Object?>[]}
              ],
              'tasks': [
                {
                  'botId': 'bot-1',
                  'botName': 'Helper',
                  'threadId': 't-1',
                  'title': 'Atlas task',
                  'status': 'failed',
                  'updated': 1700000000000,
                }
              ],
              'notices': <Object?>[],
              'reviews': <Object?>[],
              'related': <Object?>[],
              'capabilities': {
                'listPages': 0,
                'unresolved': 0,
                'noticeTurn': 1
              },
            };
          }
          return <String, Object?>{};
        case 'recoverChatAnswer':
          return {
            'ok': true,
            'verified': true,
            'threadId': args['threadId'],
            'state': 'completed',
            'reason': 'terminal_ok',
            'runId': 'run-1',
          };
        default:
          return null;
      }
    }

    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(mozeFrontendChannel, handle);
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
    for (var i = 0; i < 14; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byKey(const ValueKey('attention-entry')), findsOneWidget);
    final verify = find.byKey(const ValueKey('attention-verify-workspace'));
    expect(verify, findsOneWidget);
    final before = methods.length;
    await tester.ensureVisible(verify);
    await tester.pump();
    await tester.tap(verify);
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(
        find.byKey(const ValueKey('workspace-verify-sheet')), findsOneWidget);
    expect(find.text('Message receipts'), findsOneWidget);
    expect(find.text('Answer final state'), findsOneWidget);
    expect(find.text('File landing results'), findsOneWidget);
    expect(find.byKey(const ValueKey('workspace-verify-item-receipt:send-1')),
        findsOneWidget);
    final during = methods.sublist(before);
    expect(during, contains('recoverChatAnswer'));
    expect(
        during
            .where((m) =>
                m != 'recoverChatAnswer' &&
                m != 'getWidgetState' &&
                m != 'verifyHandoffTransfer' &&
                m != 'getComputerConnections')
            .toList(),
        isEmpty,
        reason: 'verify must only issue read-only calls: $during');
    expect(forbidden, isEmpty);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  group('item 30: read-only Verify this workspace', () {
    testWidgets(
        'pending entry exposes Verify this workspace without opening it',
        (tester) async {
      var opened = 0, verified = 0;
      await tester.pumpWidget(_app(MozeAttentionEntry(
        text: _zh,
        counts: const MozeAttentionCounts(
          items: 1,
          conversations: 1,
          unread: 0,
          pending: 1,
          approvals: 0,
          messages: 0,
          tasks: 1,
          snoozed: 0,
        ),
        sourceStates: const {
          MozeAttentionSource.messages:
              MozeAttentionSourceState(status: MozeAttentionSourceStatus.ready),
          MozeAttentionSource.inbox:
              MozeAttentionSourceState(status: MozeAttentionSourceStatus.ready),
          MozeAttentionSource.workbench:
              MozeAttentionSourceState(status: MozeAttentionSourceStatus.ready),
        },
        onOpen: () => opened++,
        onVerifyWorkspace: () => verified++,
      )));
      expect(find.text('核对当前工作区'), findsOneWidget);
      await _tap(
          tester, find.byKey(const ValueKey('attention-verify-workspace')));
      expect(verified, 1);
      expect(opened, 0);
      expect(tester.takeException(), isNull);
    });

    test(
        'separately rechecks receipts, answers and files with zero write calls',
        () async {
      final host = _VerifyHost();
      final channel = MethodChannel('test/verify_507');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, host.handle);
      addTearDown(() => TestDefaultBinaryMessengerBinding
          .instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null));
      final controller = MozeWorkspaceVerifyController(
        workspace: 'local',
        channel: channel,
        deliveries: () async => [
          _entry('send-1', thread: 't-1', text: 'Hello'),
          _entry('send-2', thread: 't-2', text: null),
        ],
        files: () async => [
          _pending('tx_found', name: 'report.pdf'),
          _pending('tx_missing', name: 'notes.txt'),
        ],
      );
      await controller.verifyAll();
      expect(host.forbidden, isEmpty);
      expect(host.calls.map((c) => c['method']).toSet(), _VerifyHost.allowed);
      expect(controller.itemsFor(MozeVerifyGroup.receipts), hasLength(2));
      expect(controller.itemsFor(MozeVerifyGroup.answers), hasLength(2));
      expect(controller.itemsFor(MozeVerifyGroup.files), hasLength(2));
      final receipt1 = controller
          .itemsFor(MozeVerifyGroup.receipts)
          .firstWhere((i) => i.id == 'receipt:send-1');
      expect(receipt1.state, MozeVerifyItemState.ok);
      expect(receipt1.detail, contains('Server confirmed delivery'));
      final receipt2 = controller
          .itemsFor(MozeVerifyGroup.receipts)
          .firstWhere((i) => i.id == 'receipt:send-2');
      expect(receipt2.state, MozeVerifyItemState.ok);
      expect(receipt2.detail, contains('answer: interrupted'));
      final answer1 = controller
          .itemsFor(MozeVerifyGroup.answers)
          .firstWhere((i) => i.id == 'answer:send-1');
      expect(answer1.state, MozeVerifyItemState.ok);
      expect(answer1.detail, contains('Final answer completed'));
      final answer2 = controller
          .itemsFor(MozeVerifyGroup.answers)
          .firstWhere((i) => i.id == 'answer:send-2');
      expect(answer2.state, MozeVerifyItemState.warning);
      expect(answer2.detail, contains('Answer was interrupted'));
      final file1 = controller
          .itemsFor(MozeVerifyGroup.files)
          .firstWhere((i) => i.id == 'file:tx_found');
      expect(file1.state, MozeVerifyItemState.ok);
      expect(file1.detail, contains('Saved on Office Mac as report.pdf'));
      final file2 = controller
          .itemsFor(MozeVerifyGroup.files)
          .firstWhere((i) => i.id == 'file:tx_missing');
      expect(file2.state, MozeVerifyItemState.failed);
      expect(file2.detail, contains('Confirmed not found'));
    });

    test('cancel ignores late results and per-item recheck still works',
        () async {
      final host = _VerifyHost()..gate = Completer<void>();
      final channel = MethodChannel('test/verify_cancel_507');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, host.handle);
      addTearDown(() => TestDefaultBinaryMessengerBinding
          .instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null));
      final controller = MozeWorkspaceVerifyController(
        workspace: 'local',
        channel: channel,
        deliveries: () async => [_entry('send-1', text: 'Hello')],
        files: () async => [],
      );
      final run = controller.verifyAll();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(controller.running, isTrue);
      expect(controller.items.where((i) => i.running), isNotEmpty);
      controller.cancel();
      expect(controller.cancelled, isTrue);
      expect(controller.running, isFalse);
      expect(controller.items.where((i) => i.running), isEmpty);
      host.gate!.complete();
      await run;
      // Late replies were ignored: items remain cancelled, not ok.
      expect(controller.itemsFor(MozeVerifyGroup.receipts).single.state,
          MozeVerifyItemState.cancelled);
      expect(controller.itemsFor(MozeVerifyGroup.answers).single.state,
          MozeVerifyItemState.cancelled);
      // Explicit per-item recheck runs only that item and updates it.
      host.gate = null;
      await controller.recheckItem('receipt:send-1');
      expect(controller.itemsFor(MozeVerifyGroup.receipts).single.state,
          MozeVerifyItemState.ok);
      expect(controller.itemsFor(MozeVerifyGroup.answers).single.state,
          MozeVerifyItemState.cancelled);
      expect(host.forbidden, isEmpty);
    });

    test('partial failure in one source leaves the other groups intact',
        () async {
      final host = _VerifyHost();
      final channel = MethodChannel('test/verify_partial_507');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, host.handle);
      addTearDown(() => TestDefaultBinaryMessengerBinding
          .instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null));
      final controller = MozeWorkspaceVerifyController(
        workspace: 'local',
        channel: channel,
        deliveries: () async => [_entry('send-1', text: 'Hello')],
        files: () async => throw StateError('ledger unavailable'),
      );
      await controller.verifyAll();
      expect(controller.groupError(MozeVerifyGroup.files), isNotNull);
      expect(controller.itemsFor(MozeVerifyGroup.receipts).single.state,
          MozeVerifyItemState.ok);
      expect(controller.itemsFor(MozeVerifyGroup.answers).single.state,
          MozeVerifyItemState.ok);
      expect(controller.itemsFor(MozeVerifyGroup.files), isEmpty);
      expect(host.forbidden, isEmpty);
    });

    testWidgets('sheet shows groups, per-item recheck and changes no writes',
        (tester) async {
      final host = _VerifyHost();
      final channel = MethodChannel('test/verify_sheet_507');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, host.handle);
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final controller = MozeWorkspaceVerifyController(
        workspace: 'local',
        channel: channel,
        zh: false,
        deliveries: () async => [_entry('send-1', text: 'Hello')],
        files: () async => [_pending('tx_found')],
      );
      addTearDown(controller.dispose);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: MozeWorkspaceVerifySheet(
            controller: controller,
            text: _en,
          ),
        ),
      ));
      await tester.pumpAndSettle();
      expect(find.text('Message receipts'), findsOneWidget);
      expect(find.text('Answer final state'), findsOneWidget);
      expect(find.text('File landing results'), findsOneWidget);
      expect(find.byKey(const ValueKey('workspace-verify-item-receipt:send-1')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('workspace-verify-item-file:tx_found')),
          findsOneWidget);
      final before = host.calls.length;
      await _tap(
          tester,
          find.byKey(
              const ValueKey('workspace-verify-recheck-receipt:send-1')));
      await tester.pumpAndSettle();
      expect(host.calls.length, greaterThan(before));
      expect(host.forbidden, isEmpty);
      expect(host.calls.map((c) => c['method']).toSet(), _VerifyHost.allowed);
      // 200% text does not overflow.
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(2)),
            child: MozeWorkspaceVerifySheet(
              controller: controller,
              text: _zh,
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });
}
