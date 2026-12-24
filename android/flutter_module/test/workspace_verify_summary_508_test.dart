import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/handoff_history.dart';
import 'package:openmausbot_flutter/widgets/moze_delivery_status.dart';
import 'package:openmausbot_flutter/widgets/moze_workspace_verify.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const channel = MethodChannel('test/verify_summary_508');

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
  });

  testWidgets('sheet reports resolved/manual/stale sources and locates items',
      (tester) async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'verifyChatSend':
          return {'ok': true, 'state': 'confirmed', 'messageId': 'msg-1'};
        case 'recoverChatAnswer':
          return {
            'ok': true,
            'verified': true,
            'state': 'interrupted',
            'runId': 'run-1'
          };
        case 'verifyHandoffTransfer':
          return {'status': 'found', 'name': 'report.pdf', 'size': 12};
        default:
          return null;
      }
    });
    final entry = MozeDeliveryEntry(
      sendId: 'send-1',
      workspace: 'local',
      botId: 'bot-1',
      groupId: '',
      threadId: 'thread-1',
      status: MozeSendStatus.failed,
      messageId: 'msg-1',
      text: 'hello',
      createdAt: DateTime.utc(2026, 12, 18),
    );
    final pending = MozePendingHandoff(
      id: 'tx_0123456789abcdef01234567',
      direction: MozeHandoffDirection.phoneToMac,
      workspace: 'local',
      deviceId: 'mac-1',
      deviceLabel: 'Studio',
      requestedName: 'report.pdf',
      size: 12,
      atMs: DateTime.utc(2026, 12, 18).millisecondsSinceEpoch,
    );
    final controller = MozeWorkspaceVerifyController(
      workspace: 'local',
      channel: channel,
      deliveries: () async => [entry],
      files: () async => [pending],
    );
    MozeDeliveryEntry? locatedDelivery;
    MozePendingHandoff? locatedPending;
    await tester.binding.setSurfaceSize(const Size(390, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: MozeWorkspaceVerifySheet(
          controller: controller,
          text: (en, zh) => zh,
          onLocateItem: (item, delivery, pending) async {
            locatedDelivery = delivery;
            locatedPending = pending;
          },
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(controller.resolvedCount, 2);
    expect(controller.manualCount, 1);
    expect(controller.sourcesNotUpdated, isEmpty);
    final summary = find.byKey(const ValueKey('workspace-verify-summary'));
    await tester.scrollUntilVisible(summary, 120,
        scrollable: find.byType(Scrollable).first);
    expect(tester.widget<Text>(summary).data,
        contains('已解决 2 项 · 待人工处理 1 项 · 全部来源已更新'));
    final locate =
        find.byKey(const ValueKey('workspace-verify-locate-receipt:send-1'));
    await tester.scrollUntilVisible(locate, -120,
        scrollable: find.byType(Scrollable).first);
    await tester.tap(locate);
    await tester.pumpAndSettle();
    expect(locatedDelivery?.sendId, 'send-1');
    expect(locatedPending, isNull);
  });

  testWidgets('partial source failure is named and not counted as handled',
      (tester) async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'recoverChatAnswer') {
        return {'ok': false, 'unsupported': true};
      }
      if (call.method == 'verifyHandoffTransfer') {
        return {'status': 'not_found'};
      }
      return {'ok': false};
    });
    final controller = MozeWorkspaceVerifyController(
      workspace: 'local',
      channel: channel,
      deliveries: () async => [
        MozeDeliveryEntry(
          sendId: 'send-2',
          workspace: 'local',
          botId: 'bot-1',
          groupId: '',
          threadId: 'thread-1',
          status: MozeSendStatus.failed,
          text: 'hello',
        ),
      ],
      files: () async => throw StateError('files ledger unavailable'),
    );
    await controller.verifyAll();
    expect(controller.manualCount, greaterThanOrEqualTo(2));
    expect(controller.sourcesNotUpdated,
        containsAll([MozeVerifyGroup.answers, MozeVerifyGroup.files]));
    expect(controller.groupError(MozeVerifyGroup.files), isNotNull);
    controller.dispose();
  });
}
