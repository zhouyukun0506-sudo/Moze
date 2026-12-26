import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/core/build_identity.dart';
import 'package:openmausbot_flutter/bridge/bridge_contract.dart';
import 'package:openmausbot_flutter/core/storage_upgrade_080.dart';
import 'package:openmausbot_flutter/features/actions/connection_health_080.dart';
import 'package:openmausbot_flutter/features/actions/model_budget_080.dart';
import 'package:openmausbot_flutter/main.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('first call with perTaskUsd 0.01, estimate 0.05 and todaySpend 0.0 is blocked', () {
    const policy = MozeModelBudgetPolicy(perTaskUsd: 0.01, dailyUsd: 10.0);
    final gate = evaluateMozeBudgetGate(
      task: const MozeTaskCostSummary(
        taskId: 'thread-first',
        modelCalls: 0,
        toolCalls: 0,
        toolDurationMs: 0,
        retries: 0,
        cachedTokens: 0,
        knownBillUsd: 0.0,
        estimatedCostUsd: 0.0,
        unknownCostCount: 0,
      ),
      todayKnownPlusEstimatedUsd: 0.0,
      nextCallEstimatedUsd: 0.05,
      policy: policy,
    );
    expect(gate.canRun, isFalse);
    expect(gate.reason, isNotEmpty);
  });

  test('consecutive calls accumulate task spend and block the second call when exceeding perTaskUsd', () {
    const policy = MozeModelBudgetPolicy(perTaskUsd: 0.08, dailyUsd: 10.0);
    final first = evaluateMozeBudgetGate(
      task: const MozeTaskCostSummary(
        taskId: 'thread-cum',
        modelCalls: 0,
        toolCalls: 0,
        toolDurationMs: 0,
        retries: 0,
        cachedTokens: 0,
        knownBillUsd: 0.0,
        estimatedCostUsd: 0.0,
        unknownCostCount: 0,
      ),
      todayKnownPlusEstimatedUsd: 0.0,
      nextCallEstimatedUsd: 0.05,
      policy: policy,
    );
    expect(first.canRun, isTrue);

    final second = evaluateMozeBudgetGate(
      task: const MozeTaskCostSummary(
        taskId: 'thread-cum',
        modelCalls: 1,
        toolCalls: 0,
        toolDurationMs: 0,
        retries: 0,
        cachedTokens: 0,
        knownBillUsd: 0.05,
        estimatedCostUsd: 0.0,
        unknownCostCount: 0,
      ),
      todayKnownPlusEstimatedUsd: 0.05,
      nextCallEstimatedUsd: 0.05,
      policy: policy,
    );
    expect(second.canRun, isFalse);
  });

  test('bridge contract accepts valid incognito action and rejects group chat or invalid TTL', () {
    expect(
      () => validateChatThreadAction({
        'action': 'incognito',
        'botId': 'bot-1',
        'threadId': 'thr-1',
        'incognito': {'ttlMs': 60000, 'localOnly': true},
      }),
      returnsNormally,
    );
    expect(
      () => validateChatThreadAction({
        'action': 'incognito',
        'botId': 'bot-1',
        'threadId': 'thr-1',
        'incognito': null,
      }),
      returnsNormally,
    );
    expect(
      () => validateChatThreadAction({
        'action': 'incognito',
        'groupId': 'grp-1',
        'threadId': 'thr-1',
        'incognito': true,
      }),
      throwsA(isA<BridgeContractError>()),
    );
    expect(
      () => validateChatThreadAction({
        'action': 'incognito',
        'botId': 'bot-1',
        'threadId': 'thr-1',
        'incognito': {'ttlMs': -1},
      }),
      throwsA(isA<BridgeContractError>()),
    );
  });

  test('task cost summary separates known bill, estimate and unknown; budget gate pauses with existing result; retry never switches paid model silently', () {
    final summary = summarizeMozeTaskCosts([
      {'taskId': 'task-A', 'kind': 'model', 'costUsd': 0.4, 'cachedTokens': 100},
      {'taskId': 'task-A', 'kind': 'model', 'costBasis': 'estimate', 'estimatedCostUsd': 0.25, 'costUsd': 0.3},
      {'taskId': 'task-A', 'kind': 'model', 'cachedTokens': 50},
      {'taskId': 'task-A', 'kind': 'tool', 'toolName': 'bash', 'durationMs': 1200},
      {'taskId': 'task-A', 'kind': 'retry'},
      {'taskId': 'task-B', 'kind': 'model', 'costUsd': 1.1},
    ]);
    final a = summary['task-A']!;
    expect(a.modelCalls, 3);
    expect(a.toolCalls, 1);
    expect(a.toolDurationMs, 1200);
    expect(a.retries, 1);
    expect(a.cachedTokens, 150);
    expect(a.knownBillUsd, closeTo(0.4, 1e-9));
    expect(a.estimatedCostUsd, closeTo(0.25, 1e-9));
    expect(a.unknownCostCount, 1);

    const policy = MozeModelBudgetPolicy(perTaskUsd: 1.0, dailyUsd: 2.0);
    final gate = evaluateMozeBudgetGate(
      task: a, todayKnownPlusEstimatedUsd: 1.3, nextCallEstimatedUsd: 0.5, policy: policy,
    );
    expect(gate.canRun, isFalse);
    expect(gate.action, 'deliver_existing_and_pause');

    // Retry when candidate fallback is a paid external model and switch is NOT allowed -> save draft & pause.
    final retry = mozeRetryModelDecision(
      originalModel: 'local-default', candidateFallbackModel: 'paid-external-pro',
      fallbackIsPaidOrExternal: true, policy: policy,
    );
    expect(retry.useFallback, isFalse);
    expect(retry.modelToUse, 'local-default');
    expect(retry.status, 'save_draft_and_pause');

    // When user explicitly permits paid/external retry switch -> allow fallback model.
    const permissive = MozeModelBudgetPolicy(perTaskUsd: 1.0, dailyUsd: 2.0, allowPaidOrExternalRetrySwitch: true);
    final allowedRetry = mozeRetryModelDecision(
      originalModel: 'local-default', candidateFallbackModel: 'paid-external-pro',
      fallbackIsPaidOrExternal: true, policy: permissive,
    );
    expect(allowedRetry.useFallback, isTrue);
    expect(allowedRetry.modelToUse, 'paid-external-pro');
    expect(allowedRetry.status, 'retry');

    // Same-model retry is allowed without switching receiver.
    final sameRetry = mozeRetryModelDecision(
      originalModel: 'local-default', candidateFallbackModel: 'local-default',
      fallbackIsPaidOrExternal: false, policy: policy,
    );
    expect(sameRetry.status, 'retry');
    expect(sameRetry.modelToUse, 'local-default');
  });

  test('read-only connection self-check reports scope, last success, auth state, capabilities and fix entry without sending or model calls', () async {
    final calledServices = <String>[];
    final fakeProbe = _RecordingProbe(calledServices);
    final email = await runMozeReadOnlyConnectionCheck('email', probe: fakeProbe, nowMs: 10000);
    expect(calledServices, ['email']);
    expect(email.accountScope, contains('me@example.test'));
    expect(email.authState, 'authorized');
    expect(email.lastSuccessAtMs, 10000);
    expect(email.canDo, contains('经确认后发送邮件'));
    expect(email.fixEntry, isNotEmpty);
    expect(jsonEncode(email.toJson()).toLowerCase(), isNot(contains('password')));

    final denied = await runMozeReadOnlyConnectionCheck('denied-svc', probe: fakeProbe, nowMs: 10001);
    expect(denied.authState, 'denied');
    expect(denied.fixEntry, isNotEmpty);
    expect(denied.lastSuccessAtMs, isNull);

    final gmail = await runMozeReadOnlyConnectionCheck('gmail', probe: fakeProbe, nowMs: 10002);
    expect(gmail.authState, 'authorized');
    expect(gmail.accountScope, contains('work@gmail.com'));
    expect(gmail.lastSuccessAtMs, 10002);
  });

  test('storage cleaning preview protects backups/materials and upgrade check enforces channel/signature/backup/identity', () {
    const cats = MozeStorageCategories(cacheBytes: 100, downloadsBytes: 200, projectMaterialsBytes: 500, backupBytes: 900);
    final preview = buildMozeStorageCleanPreview(cats, includeCategories: {'backups', 'projectMaterials', 'cache'});
    expect(preview.includedCategories, ['cache'], reason: 'backups and materials never cleanable by preview');
    expect(preview.cleanableBytes, 100);
    expect(preview.keptBytes, 1600);

    final badUpgrade = verifyMozeUpgradePackage(
      installedChannel: 'daily', candidateChannel: 'community',
      installedBuildId: 'aaa', candidateBuildId: 'aaa',
      signatureMatches: false, hasVerifiedRecoverableBackup: false, schemaCompatible: true,
    );
    expect(badUpgrade.allowed, isFalse);
    expect(badUpgrade.reasons.length, greaterThanOrEqualTo(4));

    final okUpgrade = verifyMozeUpgradePackage(
      installedChannel: 'daily', candidateChannel: 'daily',
      installedBuildId: 'aaa', candidateBuildId: 'bbb',
      signatureMatches: true, hasVerifiedRecoverableBackup: true, schemaCompatible: true,
    );
    expect(okUpgrade.allowed, isTrue);
  });

  testWidgets('About copy version summary copies full build/runtime hashes and channel with no local paths', (tester) async {
    final hashA = 'a' * 64;
    final hashB = 'b' * 64;
    const channel = MethodChannel('com.openmausbot.android/frontend');
    final channelCalls = <MethodCall>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      channelCalls.add(call);
      if (call.method == 'getAboutInfo') {
        return {
          'appVersion': '0.7.0', 'versionCode': 700, 'packageName': 'app.moze.android',
          'channel': 'app.moze.android', 'binarySha256': hashA, 'runtimeEntrySha256': hashB,
          'assetHash': 'c' * 64, 'sdk': 'Android 36', 'model': 'Pixel', 'manufacturer': 'Google',
          'android': '16', 'serverVersion': '0.7.0',
        };
      }
      if (call.method == 'getVersionInfo') {
        return {'version': '0.7.0', 'build': 700};
      }
      if (call.method == 'getDiagnosticsPreview') {
        return {'ok': false};
      }
      if (call.method == 'getOpenFailureReport') return null;
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));

    String? copiedText;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copiedText = (call.arguments as Map?)?['text'] as String?;
        return null;
      }
      if (call.method == 'Clipboard.getData') {
        return <String, Object?>{'text': copiedText};
      }
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));

    await tester.pumpWidget(const MaterialApp(
      locale: Locale('zh'),
      supportedLocales: [Locale('en'), Locale('zh')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: Scaffold(body: HelpAboutPage()),
    ));
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    final finder = find.byKey(const ValueKey('diagnostics-copy-summary'));
    expect(finder, findsOneWidget);
    await tester.ensureVisible(finder);
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(finder);
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pump(const Duration(milliseconds: 100));
    final text = copiedText ?? '';
    expect(text, contains(hashA), reason: 'copied text must include full binary sha256');
    expect(text, contains(hashB), reason: 'copied text must include full runtime sha256');
    expect(text, contains('channel: app.moze.android'));
    expect(text, isNot(contains('/Users/')));
    expect(tester.takeException(), isNull);
  });
}

class _RecordingProbe implements MozeConnectionReadProbe {
  _RecordingProbe(this.calls);
  final List<String> calls;

  @override
  Future<Map<String, Object?>> readStatus(String service) async {
    calls.add(service);
    if (service == 'email') {
      return {
        'ok': true,
        'data': {
          'state': 'connected',
          'accounts': [
            {
              'address': 'me@example.test', 'imapHost': 'imap', 'smtpHost': 'smtp',
              'password': 'should-never-appear',
            },
          ],
        },
      };
    }
    if (service == 'gmail') {
      return {
        'ok': true,
        'data': {
          'configured': true,
          'services': {
            'gmail': {
              'connected': true,
              'pending': false,
              'status': 'ACTIVE',
              'accounts': [
                {'id': 'acc-1', 'status': 'ACTIVE', 'alias': 'work@gmail.com'},
              ],
            },
          },
        },
      };
    }
    return {'ok': false, 'code': 'denied'};
  }
}
