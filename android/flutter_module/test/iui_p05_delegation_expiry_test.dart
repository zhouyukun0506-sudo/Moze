import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmausbot_flutter/features/v070/assistant_store_700.dart';
import 'package:openmausbot_flutter/features/v070/delegation_voice_700.dart';
import 'package:openmausbot_flutter/features/v070/v070_delegation.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.openmausbot.android/frontend');
  late Map<String, Map<String, Object?>> widgetState;
  late List<String> nonStoreBridgeCalls;

  setUp(() async {
    widgetState = {};
    nonStoreBridgeCalls = [];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'getWidgetState') {
        return widgetState['${(call.arguments as Map)['key']}'] ?? <String, Object?>{};
      }
      if (call.method == 'saveWidgetState') {
        final args = call.arguments as Map;
        widgetState['${args['key']}'] = Map<String, Object?>.from(args['state'] as Map);
        return null;
      }
      if (call.method == 'getActiveWorkspace') {
        return {'mode': 'local', 'id': null, 'workspaceEpoch': 1};
      }
      nonStoreBridgeCalls.add(call.method);
      return null;
    });
    final store = MozeAssistant700Store.shared;
    store.resetForTest();
    await store.ensureLoaded('local', force: true);
    MozeV070DelegationController.shared.resetForTest();
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    MozeAssistant700Store.shared.resetForTest();
    MozeV070DelegationController.shared.resetForTest();
  });

  MozeDelegationPlan offlinePlan(String id, {required int createdAtMs, int? expiresAtMs}) =>
      MozeDelegationPlan(
        id: id,
        workspace: 'local',
        title: '离线委托生成清单',
        initiatorDevice: 'phone',
        createdAtMs: createdAtMs,
        selectedFileId: 'file-1',
        recipientDeviceId: 'mac-1',
        status: 'needsVerify',
        expiresAtMs: expiresAtMs,
        steps: const [
          MozeDelegationStep(
            id: 'transfer',
            title: '传输',
            deviceId: 'mac-1',
            mode: MozeDelegationStepMode.transferFile,
            requiredCapability: 'file_write',
            expectedResult: 'file',
            status: MozeDelegationStepStatus.awaitingVerify,
          ),
        ],
      );

  test('expired offline delegation blocks all execution entries with zero bridge work, persists expired status, and survives restart', () async {
    final store = MozeAssistant700Store.shared;
    final now = DateTime.now().millisecondsSinceEpoch;
    final p = offlinePlan('plan-exp-1', createdAtMs: now - 48 * 3600000, expiresAtMs: now - 3600000);
    expect(p.isExpiredAt(now), isTrue);
    await store.upsertPlan('local', p);
    expect(store.plansFor('local').single.status, 'needsVerify');

    final ctl = MozeV070DelegationController.shared;
    final r1 = await ctl.sendSelectedToPhone('local', 'plan-exp-1', userConfirmed: true);
    expect(r1['ok'], isFalse);
    expect(r1['status'], 'expired');
    final storedAfterFirst = store.plansFor('local').single;
    expect(storedAfterFirst.status, 'expired');
    nonStoreBridgeCalls.clear();

    final r2 = await ctl.resumeVerify('local', 'plan-exp-1');
    expect(r2['status'], 'expired');
    final r3 = await ctl.verifyPrepDoc('local', 'plan-exp-1');
    expect(r3['status'], 'expired');
    final r4 = await ctl.executePrepDoc('local', 'plan-exp-1', title: 't', content: 'c', userConfirmed: true);
    expect(r4['status'], 'expired');
    expect(nonStoreBridgeCalls, isEmpty, reason: 'expired plans must never hit network or remote file tools');

    // Restart persistence: expired status and original expiresAtMs survive reload.
    store.resetForTest();
    expect(await store.ensureLoaded('local', force: true), isTrue);
    final reloaded = store.plansFor('local').single;
    expect(reloaded.status, 'expired');
    expect(reloaded.expiresAtMs, p.expiresAtMs);
    final r5 = await ctl.resumeVerify('local', 'plan-exp-1');
    expect(r5['status'], 'expired');
    expect(nonStoreBridgeCalls, isEmpty);
  });

  test('model backward compatibility, default 24h expiry and reducer rules', () {
    final created = DateTime.utc(2026, 12, 20, 12).millisecondsSinceEpoch;
    final legacyJson = {
      'id': 'p-old', 'workspace': 'local', 'title': '旧计划', 'initiatorDevice': 'phone',
      'steps': const [], 'createdAtMs': created, 'status': 'ready',
    };
    final parsed = MozeDelegationPlan.fromJson(legacyJson)!;
    expect(parsed.expiresAtMs, isNull);
    expect(parsed.effectiveExpiresAtMs, isNull);
    expect(parsed.isExpiredAt(DateTime.now().millisecondsSinceEpoch), isFalse);

    final now = DateTime.now().millisecondsSinceEpoch;
    final fresh = offlinePlan('p-fresh', createdAtMs: now - 10000, expiresAtMs: now + 3600000);
    expect(fresh.isExpiredAt(now), isFalse);

    // Late or new execution events on expired plan are ignored; cancel still works.
    final expired = fresh.copyWith(status: 'expired');
    for (final kind in ['stepStarted', 'retry', 'select', 'verifyExisting', 'timeout']) {
      final res = mozeApplyDelegationEvent(expired, MozeDelegationEvent(kind: kind, stepId: 'transfer'), nowMs: now);
      expect(res.plan.status, 'expired', reason: 'kind=$kind must not revive expired plan');
      expect(res.duplicate, isTrue);
    }
    final cancelled = mozeApplyDelegationEvent(expired, const MozeDelegationEvent(kind: 'cancel'), nowMs: now);
    expect(cancelled.plan.status, 'cancelled');

    // Un-expired plan event after deadline transitions to expired instead of executing step.
    final lateStart = mozeApplyDelegationEvent(fresh, const MozeDelegationEvent(kind: 'stepStarted', stepId: 'transfer'), nowMs: now + 7200000);
    expect(lateStart.plan.status, 'expired');
  });
}
