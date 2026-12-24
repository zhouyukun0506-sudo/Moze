import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/features/v060/v060.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.openmausbot.android/frontend');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() {
    MozeContinuationController.shared.resetForTest();
    messenger.setMockMethodCallHandler(channel, null);
  });

  test('Handoff enforces non-shared gate, dropped-receipt read-only verify & IME guard',
      () async {
    final calls = <String>[];
    var simulatedDropped = true;

    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      if (call.method == 'offerContinuationHandoff') {
        if (simulatedDropped) {
          throw PlatformException(code: 'timeout', message: 'Dropped receipt');
        }
      }
      if (call.method == 'verifyContinuationHandoff') {
        return {
          'handoff': {
            'handoffId': call.arguments['handoffId'],
            'direction': 'phoneToMac',
            'deviceId': 'mac_01',
            'deviceLabel': 'QA Mac',
            'workspaceScope': 'mac:mac_01',
            'hasSharedWorkspaceAccess': true,
            'location': {'threadId': 't1', 'messageId': 'm2'},
            'status': 'pending',
            'writeCount': 0,
            'updatedAtMs': 5000,
          },
        };
      }
      if (call.method == 'respondContinuationHandoff') {
        return {
          'handoff': {
            'handoffId': call.arguments['handoffId'],
            'direction': 'phoneToMac',
            'deviceId': 'mac_01',
            'deviceLabel': 'QA Mac',
            'workspaceScope': 'mac:mac_01',
            'hasSharedWorkspaceAccess': true,
            'location': {'threadId': 't1', 'messageId': 'm2'},
            'status': 'accepted',
            'writeCount': 0,
            'draftText': 'Phone unsent draft',
            'updatedAtMs': 6000,
          },
        };
      }
      return null;
    });

    final ctrl = MozeContinuationController.shared;

    // Non-shared workspace cannot send workspace draft/attachments without docCopy.
    final blocked = await ctrl.offerHandoff(
      deviceId: 'mac_01',
      deviceLabel: 'QA Mac',
      workspaceScope: 'local',
      hasSharedWorkspaceAccess: false,
      location: const {'threadId': 't1'},
      consent: const MozeContinuationConsent(includeDraft: true),
      draftText: 'Local private draft',
    );
    expect(blocked, isNull);
    expect(ctrl.lastStatus, MozeContinuationUiStatus.failed);

    // Dropped receipt transitions to needsVerify and does NOT blindly re-offer.
    final dropped = await ctrl.offerHandoff(
      deviceId: 'mac_01',
      deviceLabel: 'QA Mac',
      workspaceScope: 'mac:mac_01',
      hasSharedWorkspaceAccess: true,
      location: const {'threadId': 't1', 'messageId': 'm2'},
      consent: const MozeContinuationConsent(includeDraft: true),
      draftText: 'Phone unsent draft',
    );
    expect(dropped, isNull);
    expect(ctrl.lastStatus, MozeContinuationUiStatus.needsVerify);

    final verified = await ctrl.verifyReadOnly(
      handoffId: ctrl.lastHandoffId!,
      deviceId: 'mac_01',
      workspaceScope: 'mac:mac_01',
    );
    expect(verified?.writeCount, 0);
    expect(ctrl.lastStatus, MozeContinuationUiStatus.waitingPeer);

    // IME composing blocks immediate accept rewrite.
    final blockedIme = await ctrl.respond(
      item: verified!,
      decision: 'accept',
      workspaceScope: 'mac:mac_01',
      isComposing: true,
    );
    expect(blockedIme, isNull);
    expect(calls, isNot(contains('respondContinuationHandoff')));

    final accepted = await ctrl.respond(
      item: verified,
      decision: 'accept',
      workspaceScope: 'mac:mac_01',
      isComposing: false,
    );
    expect(accepted?.status, 'accepted');
    expect(ctrl.independentDraftFor('mac:mac_01:t1'), 'Phone unsent draft');
  });

  testWidgets('MozeHandoffTriggerChip and MozeIncomingHandoffBanner render states',
      (tester) async {
    final ctrl = MozeContinuationController.shared;
    const item = MozeContinuationHandoffRecord(
      handoffId: 'h1',
      direction: 'phoneToMac',
      deviceId: 'phone_1',
      deviceLabel: 'Pixel QA',
      workspaceScope: 'mac:mac_01',
      hasSharedWorkspaceAccess: true,
      location: {'threadId': 't1', 'threadTitle': 'Friday Sprint'},
      status: 'pending',
      writeCount: 0,
      draftText: 'Review step 3 numbers',
      updatedAtMs: 1000,
    );
    ctrl.seedForTest(item);

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Column(
          children: [
            MozeHandoffTriggerChip(
              controller: ctrl,
              workspaceScope: 'mac:mac_01',
              deviceId: 'mac_01',
              onOpenSheet: () {},
            ),
            MozeIncomingHandoffBanner(
              item: item,
              workspaceScope: 'mac:mac_01',
              controller: ctrl,
              isComposing: false,
              onAccepted: (_) {},
            ),
          ],
        ),
      ),
    ));

    expect(find.text('Accept'), findsOneWidget);
    expect(find.text('Later'), findsOneWidget);
    expect(find.text('Review step 3 numbers'), findsOneWidget);
  });
}
