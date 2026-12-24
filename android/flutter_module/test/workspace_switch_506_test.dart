import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/core/moze_bridge.dart';
import 'package:openmausbot_flutter/widgets/moze_workspace_switch.dart';
import 'package:openmausbot_flutter/workspace_switch.dart';

const _from = MozeSwitchTarget(label: 'This device');
const _to = MozeSwitchTarget(computerId: 'studio', label: 'Studio Mac');

MozeSwitchPreview _preview({
  MozeSwitchTarget from = _from,
  MozeSwitchTarget to = _to,
  MozeSwitchImpact impact = MozeSwitchImpact.empty,
}) =>
    MozeSwitchPreview(
      generation: 7,
      from: from,
      to: to,
      impact: impact,
    );

Widget _app({
  required Widget home,
  bool zh = false,
  double textScale = 1,
  bool disableAnimations = false,
}) =>
    MaterialApp(
      locale: Locale(zh ? 'zh' : 'en'),
      supportedLocales: const [Locale('en'), Locale('zh')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: TextScaler.linear(textScale),
          disableAnimations: disableAnimations,
        ),
        child: child!,
      ),
      home: home,
    );

class _FakeHost {
  Map<String, Object?> state = <String, Object?>{
    'conversation': 'bot:thread-1',
    'draft': '还没发出去的草稿',
    'selection': const [1, 4],
    'attachments': const ['report.pdf'],
    'scroll': 128.5,
    'queue': const ['send-1'],
    'uploads': const ['tx-1'],
  };
  int commits = 0;
  int verifies = 0;
  final List<String> log = [];

  Map<String, Object?> snapshot() => <String, Object?>{
        ...state,
        'selection': List<Object?>.from(state['selection']! as List),
        'attachments': List<Object?>.from(state['attachments']! as List),
        'queue': List<Object?>.from(state['queue']! as List),
        'uploads': List<Object?>.from(state['uploads']! as List),
      };

  Future<MozeSwitchTarget?> verify(MozeSwitchTarget target) async {
    verifies++;
    log.add('verify:${target.scope}');
    return target;
  }

  Future<bool> commit(MozeSwitchTarget target) async {
    commits++;
    log.add('commit:${target.scope}');
    return true;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('items 24-25: switch impact, confirmation and cancel', () {
    test('no impact keeps the original one-step switch', () {
      final controller = MozeWorkspaceSwitchController();
      final preview = controller.begin(
        from: _from,
        to: _to,
        impact: MozeSwitchImpact.collect(),
      );
      expect(preview.impact.isEmpty, isTrue);
      expect(preview.impact.needsConfirmation, isFalse);
      expect(preview.needsConfirmation, isFalse);
      expect(preview.canConfirm, isTrue);
    });

    test('impact counts, outcomes and bilingual labels', () {
      final impact = MozeSwitchImpact.collect(
        drafts: 2,
        queuedSends: 1,
        uploads: 3,
        runningTasks: 4,
        remoteSessions: 1,
      );
      expect(impact.items.length, 5);
      expect(impact.countOf(MozeSwitchImpactKind.drafts), 2);
      expect(impact.countOf(MozeSwitchImpactKind.uploads), 3);
      expect(impact.hasBlocking, isTrue);
      expect(MozeSwitchImpactKind.drafts.outcome, MozeSwitchOutcome.pauses);
      expect(MozeSwitchImpactKind.runningTasks.outcome,
          MozeSwitchOutcome.continues);
      expect(MozeSwitchImpactKind.uploads.outcome,
          MozeSwitchOutcome.needsHandling);
      expect(MozeSwitchImpactKind.remoteSessions.blocksSwitch, isTrue);
      expect(MozeSwitchImpactKind.queuedSends.blocksSwitch, isFalse);
      expect(MozeSwitchImpactKind.drafts.title(false), 'Unsaved drafts');
      expect(MozeSwitchImpactKind.drafts.title(true), '未保存草稿');
      expect(mozeSwitchOutcomeLabel(MozeSwitchOutcome.pauses, true), '暂停');
      expect(mozeSwitchOutcomeLabel(MozeSwitchOutcome.continues, false),
          'Continues');
      // Negative/garbage counts never create phantom rows.
      expect(MozeSwitchImpact.collect(drafts: -3).isEmpty, isTrue);
    });

    test('cancel, offline, revoked and outside notification never touch host state',
        () async {
      final host = _FakeHost();
      final before = host.snapshot();
      final controller = MozeWorkspaceSwitchController();
      final impact = MozeSwitchImpact.collect(drafts: 1, queuedSends: 1);

      final preview = controller.begin(from: _from, to: _to, impact: impact);
      expect(preview.needsConfirmation, isTrue);
      expect(preview.canConfirm, isTrue);
      controller.cancel(preview);
      expect(host.state, before);
      expect(controller.pending, isNull);
      expect(host.commits, 0);

      // A cancelled preview can never be confirmed later.
      final late = await controller.confirm(preview,
          verifyTarget: host.verify, commit: host.commit);
      expect(late.status, MozeSwitchResultStatus.notPending);
      expect(host.commits, 0);
      expect(host.state, before);

      // Target goes offline between confirmation and commit.
      final offline = controller.begin(from: _from, to: _to, impact: impact);
      final offlineResult = await controller.confirm(
        offline,
        verifyTarget: (_) async => _to.copyWith(state: MozeSwitchTargetState.offline),
        commit: host.commit,
      );
      expect(offlineResult.status, MozeSwitchResultStatus.targetUnavailable);
      expect(host.commits, 0);
      expect(host.state, before);

      // Grant was just revoked.
      final revoked = controller.begin(from: _from, to: _to, impact: impact);
      final revokedResult = await controller.confirm(
        revoked,
        verifyTarget: (_) async => _to.copyWith(state: MozeSwitchTargetState.revoked),
        commit: host.commit,
      );
      expect(revokedResult.status, MozeSwitchResultStatus.targetUnavailable);
      expect(host.commits, 0);
      expect(host.state, before);

      // A notification arrives while the preview is open.
      final notified = controller.begin(from: _from, to: _to, impact: impact);
      controller.noteExternalEvent();
      var verifyCalls = 0;
      final notifiedResult = await controller.confirm(
        notified,
        verifyTarget: (target) async {
          verifyCalls++;
          return target;
        },
        commit: host.commit,
      );
      expect(notifiedResult.status, MozeSwitchResultStatus.changedDuringPreview);
      expect(verifyCalls, 0);
      expect(host.commits, 0);
      expect(host.state, before);
    });

    test('notification during target verification aborts before commit', () async {
      final host = _FakeHost();
      final controller = MozeWorkspaceSwitchController();
      final impact = MozeSwitchImpact.collect(runningTasks: 1);
      final preview = controller.begin(from: _from, to: _to, impact: impact);
      final gate = Completer<MozeSwitchTarget?>();
      final future = controller.confirm(
        preview,
        verifyTarget: (_) => gate.future,
        commit: host.commit,
      );
      controller.noteExternalEvent();
      gate.complete(_to);
      final result = await future;
      expect(result.status, MozeSwitchResultStatus.changedDuringPreview);
      expect(host.commits, 0);
      expect(host.state, _FakeHost().snapshot());
    });

    test('blocking impacts require handling first; valid confirm commits exactly once',
        () async {
      final host = _FakeHost();
      final controller = MozeWorkspaceSwitchController();
      final blocking = MozeSwitchImpact.collect(uploads: 1);
      final blocked = controller.begin(from: _from, to: _to, impact: blocking);
      expect(blocked.canConfirm, isFalse);
      final blockedResult = await controller.confirm(blocked,
          verifyTarget: host.verify, commit: host.commit);
      expect(blockedResult.status, MozeSwitchResultStatus.blockedByImpact);
      expect(host.verifies, 0);
      expect(host.commits, 0);

      final remote = controller.begin(
          from: _from,
          to: _to,
          impact: MozeSwitchImpact.collect(remoteSessions: 1));
      expect(remote.canConfirm, isFalse);
      final remoteResult = await controller.confirm(remote,
          verifyTarget: host.verify, commit: host.commit);
      expect(remoteResult.status, MozeSwitchResultStatus.blockedByImpact);
      expect(host.commits, 0);

      final pauses = MozeSwitchImpact.collect(
          drafts: 2, queuedSends: 1, runningTasks: 3);
      final preview = controller.begin(from: _from, to: _to, impact: pauses);
      expect(preview.canConfirm, isTrue);
      final result = await controller.confirm(preview,
          verifyTarget: host.verify, commit: host.commit);
      expect(result.status, MozeSwitchResultStatus.switched);
      expect(host.log, ['verify:mac:studio', 'commit:mac:studio']);
      expect(host.commits, 1);

      // Double confirm cannot commit twice.
      final again = await controller.confirm(preview,
          verifyTarget: host.verify, commit: host.commit);
      expect(again.status, MozeSwitchResultStatus.notPending);
      expect(host.commits, 1);
    });

    test('changed target identity and failing commit are refused', () async {
      final host = _FakeHost();
      final controller = MozeWorkspaceSwitchController();
      final impact = MozeSwitchImpact.collect(drafts: 1);
      final first = controller.begin(from: _from, to: _to, impact: impact);
      final changed = await controller.confirm(first,
          verifyTarget: (_) async =>
              const MozeSwitchTarget(computerId: 'other', label: 'Other'),
          commit: host.commit);
      expect(changed.status, MozeSwitchResultStatus.targetUnavailable);
      expect(host.commits, 0);

      final second = controller.begin(from: _from, to: _to, impact: impact);
      final failed = await controller.confirm(second,
          verifyTarget: host.verify, commit: (_) async => false);
      expect(failed.status, MozeSwitchResultStatus.commitFailed);
      expect(failed.switched, isFalse);

      final third = controller.begin(from: _from, to: _to, impact: impact);
      final threw = await controller.confirm(third,
          verifyTarget: host.verify, commit: (_) async => throw StateError('x'));
      expect(threw.status, MozeSwitchResultStatus.commitFailed);

      expect(mozeSwitchResultMessage(MozeSwitchResultStatus.cancelled, true),
          contains('保持不变'));
    });

    testWidgets('preview shows destination, counts and outcomes; cancel and confirm',
        (tester) async {
      final impact = MozeSwitchImpact.collect(
          drafts: 2, queuedSends: 1, uploads: 1, runningTasks: 3, remoteSessions: 1);
      final preview = _preview(impact: impact);
      bool? result;
      await tester.pumpWidget(_app(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                result = await showMozeWorkspaceSwitchPreview(context,
                    preview: preview);
              },
              child: const Text('open'),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('Switch to Studio Mac?'), findsOneWidget);
      expect(find.textContaining('From: This device'), findsOneWidget);
      expect(find.textContaining('To: Studio Mac (mac:studio)'), findsOneWidget);
      expect(find.text('Unsaved drafts · 2'), findsOneWidget);
      expect(find.text('Messages waiting to send · 1'), findsOneWidget);
      expect(find.text('Active file transfers · 1'), findsOneWidget);
      expect(find.text('Running tasks · 3'), findsOneWidget);
      expect(find.text('Remote control sessions · 1'), findsOneWidget);
      expect(find.text('Pauses'), findsNWidgets(2));
      expect(find.text('Continues'), findsOneWidget);
      expect(find.text('Needs handling first'), findsNWidgets(2));
      expect(find.textContaining('Nothing is closed, sent or approved'),
          findsOneWidget);
      // Uploads/remote sessions are blocking: confirm is disabled.
      final confirm = tester.widget<FilledButton>(
          find.byKey(const ValueKey('workspace-switch-confirm')));
      expect(confirm.onPressed, isNull);
      await tester.tap(find.byKey(const ValueKey('workspace-switch-cancel')));
      await tester.pumpAndSettle();
      expect(result, isFalse);

      // Without blocking items, the person can confirm.
      final allowed = _preview(
          impact: MozeSwitchImpact.collect(drafts: 1, runningTasks: 1));
      await tester.pumpWidget(_app(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                result = await showMozeWorkspaceSwitchPreview(context,
                    preview: allowed);
              },
              child: const Text('open'),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('workspace-switch-confirm')));
      await tester.pumpAndSettle();
      expect(result, isTrue);
    });

    testWidgets('offline or revoked destination explains why switching is unavailable',
        (tester) async {
      for (final entry in {
        MozeSwitchTargetState.offline: 'This device is offline.',
        MozeSwitchTargetState.revoked: 'Access was revoked or expired. Authorize it again.',
        MozeSwitchTargetState.unpaired: 'This device is no longer paired.',
      }.entries) {
        final preview = _preview(
          impact: MozeSwitchImpact.collect(drafts: 1),
          to: _to.copyWith(state: entry.key),
        );
        await tester.pumpWidget(_app(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showMozeWorkspaceSwitchPreview(context,
                    preview: preview),
                child: const Text('open'),
              ),
            ),
          ),
        ));
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        expect(find.text(entry.value), findsOneWidget);
        final confirm = tester.widget<FilledButton>(
            find.byKey(const ValueKey('workspace-switch-confirm')));
        expect(confirm.onPressed, isNull);
        await tester.tap(find.byKey(const ValueKey('workspace-switch-cancel')));
        await tester.pumpAndSettle();
      }
    });

    testWidgets('compact phone at 200% text in English and Chinese has no overflow',
        (tester) async {
      tester.view.physicalSize = const Size(360, 740);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final preview = _preview(
        impact: MozeSwitchImpact.collect(
            drafts: 99, queuedSends: 12, uploads: 2, runningTasks: 5, remoteSessions: 1),
      );
      for (final zh in [false, true]) {
        await tester.pumpWidget(_app(
          zh: zh,
          textScale: 2,
          disableAnimations: true,
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showMozeWorkspaceSwitchPreview(context,
                    preview: preview),
                child: const Text('open'),
              ),
            ),
          ),
        ));
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byKey(const ValueKey('workspace-switch-preview')),
            findsOneWidget);
        if (zh) {
          expect(find.text('切换到 Studio Mac？'), findsOneWidget);
          expect(find.text('未保存草稿 · 99'), findsOneWidget);
          expect(find.text('需先处理'), findsNWidgets(2));
          expect(find.text('暂停'), findsNWidgets(2));
          expect(find.text('继续'), findsOneWidget);
        } else {
          expect(find.text('Switch to Studio Mac?'), findsOneWidget);
        }
        await tester.tap(find.byKey(const ValueKey('workspace-switch-cancel')));
        await tester.pumpAndSettle();
      }
    });
  });

  group('item 26: resume last work and shared-grant expiry', () {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    late Map<String, Object?> store;
    late List<String> methods;
    final fixed = DateTime.utc(2026, 12, 18, 10);

    setUp(() {
      store = {};
      methods = [];
      MozeWorkspaceResumeStore.resetForTesting();
      MozeWorkspaceResumeStore.clock = () => fixed;
      messenger.setMockMethodCallHandler(mozeFrontendChannel, (call) async {
        methods.add(call.method);
        final args = call.arguments is Map ? call.arguments as Map : const {};
        if (call.method == 'getWidgetState') {
          return store['${args['key']}'];
        }
        if (call.method == 'saveWidgetState') {
          store['${args['key']}'] = args['state'];
          return null;
        }
        throw MissingPluginException(call.method);
      });
    });

    tearDown(() {
      messenger.setMockMethodCallHandler(mozeFrontendChannel, null);
      MozeWorkspaceResumeStore.resetForTesting();
    });

    test('remembers conversation and reading position per workspace across restart',
        () async {
      final storeA = MozeWorkspaceResumeStore.forWorkspace('mac:studio');
      await storeA.remember(
        deviceId: 'studio',
        botId: 'assistant',
        groupId: '',
        threadId: 'thread-42',
        messageId: 'msg-7',
        fraction: 0.35,
      );
      final saved = store['${storeA.storageKey}'] as Map;
      final entry = saved['entry'] as Map;
      // Only identifiers and a fraction are persisted: no message text,
      // draft body, attachments, credentials or handles.
      expect(entry.keys.toSet(), {
        'workspace',
        'deviceId',
        'botId',
        'groupId',
        'threadId',
        'messageId',
        'fraction',
        'savedAt'
      });
      expect(saved.keys.toSet(), {'v', 'workspace', 'entry'});
      expect(methods.toSet(), {'getWidgetState', 'saveWidgetState'});

      // Simulated process restart: in-memory state is gone, storage remains.
      MozeWorkspaceResumeStore.resetForTesting();
      MozeWorkspaceResumeStore.clock = () => fixed;
      final reopened = MozeWorkspaceResumeStore.forWorkspace('mac:studio');
      final decision = await reopened.restore();
      expect(decision.status, MozeResumeStatus.resume);
      final plan = decision.plan!;
      expect(plan.entry.botId, 'assistant');
      expect(plan.entry.threadId, 'thread-42');
      expect(plan.entry.messageId, 'msg-7');
      expect(plan.entry.fraction, 0.35);
      // Resuming never auto-sends, approves, restores control or replays keys.
      expect(plan.restoresConversation, isTrue);
      expect(plan.autoSendsDraft, isFalse);
      expect(plan.autoApproves, isFalse);
      expect(plan.restoresRemoteControl, isFalse);
      expect(plan.replaysKeyboardEvents, isFalse);
      expect(plan.restoresDraftText, isFalse);
      final reading = plan.readingFor(['msg-1', 'msg-7', 'msg-8']);
      expect(reading.anchorFound, isTrue);
      expect(reading.anchorMessageId, 'msg-7');
      expect(reading.usable, isTrue);
    });

    test('device + workspace isolation and reset on other scope', () async {
      final local = MozeWorkspaceResumeStore.forWorkspace('local');
      final mac = MozeWorkspaceResumeStore.forWorkspace('mac:studio');
      expect(local.storageKey, isNot(mac.storageKey));
      await mac.remember(
          botId: 'a', groupId: '', threadId: 't1', messageId: 'm1');
      final localDecision = await local.restore();
      expect(localDecision.status, MozeResumeStatus.none);
      final macDecision = await mac.restore();
      expect(macDecision.canResume, isTrue);
      await mac.forget();
      expect((await mac.restore()).status, MozeResumeStatus.none);
      expect(((store['${mac.storageKey}'] as Map)['entry']), isNull);
    });

    test('reading position falls back safely when anchor is gone', () {
      final present = mozeResolveReadingPosition(
          messageIds: ['a', 'b'], anchorMessageId: 'b', fraction: 0.4);
      expect(present.anchorFound, isTrue);
      expect(present.anchorMessageId, 'b');
      expect(present.usable, isTrue);
      final gone = mozeResolveReadingPosition(
          messageIds: ['a'], anchorMessageId: 'deleted', fraction: 0.6);
      expect(gone.anchorFound, isFalse);
      expect(gone.anchorMessageId, isNull);
      expect(gone.fraction, 0.6);
      expect(gone.usable, isTrue);
      final goneNoOffset = mozeResolveReadingPosition(
          messageIds: const [], anchorMessageId: 'deleted', fraction: 0);
      expect(goneNoOffset.usable, isFalse);
      expect(goneNoOffset.anchorMessageId, isNull);
      final sanitized = mozeResolveReadingPosition(
          messageIds: ['a'], anchorMessageId: 'a', fraction: double.nan);
      expect(sanitized.fraction, 0);
      expect(sanitized.anchorFound, isTrue);
    });

    test('malformed stored record and invalid ids are rejected', () async {
      final storeA = MozeWorkspaceResumeStore.forWorkspace('mac:studio');
      await storeA.remember(
          botId: 'a', groupId: '', threadId: 't1', fraction: 0.5);
      expect(storeA.cachedEntry, isNotNull);
      await storeA.remember(
          botId: 'a', groupId: '', threadId: 't1', fraction: 2.5);
      // Invalid fraction is not written over the valid entry.
      expect(storeA.cachedEntry!.fraction, 0.5);
      await storeA.remember(botId: '../bad', groupId: '', threadId: 't1');
      expect(storeA.cachedEntry!.botId, 'a');

      store['${storeA.storageKey}'] = {
        'v': 1,
        'workspace': 'mac:studio',
        'entry': {
          'workspace': 'mac:studio',
          'botId': 'a',
          'groupId': '',
          'threadId': 't1',
          'fraction': 3,
          'savedAt': 99,
        }
      };
      MozeWorkspaceResumeStore.resetForTesting();
      final reopened = MozeWorkspaceResumeStore.forWorkspace('mac:studio');
      expect((await reopened.restore()).status, MozeResumeStatus.none);

      store['${storeA.storageKey}'] = {
        'v': 1,
        'workspace': 'mac:studio',
        'entry': {
          'workspace': 'local',
          'botId': 'a',
          'groupId': '',
          'threadId': 't1',
          'fraction': 0.2,
          'savedAt': 99,
          'content': 'peer secret',
        }
      };
      MozeWorkspaceResumeStore.resetForTesting();
      final wrongScope = MozeWorkspaceResumeStore.forWorkspace('mac:studio');
      expect((await wrongScope.restore()).status, MozeResumeStatus.none);
    });

    test('expired or revoked shared grant purges cached entry and exposes nothing',
        () async {
      final shared = MozeWorkspaceResumeStore.forWorkspace('mac:studio');
      final expiry = fixed.add(const Duration(minutes: 5));
      await shared.remember(
        botId: 'a',
        groupId: '',
        threadId: 't1',
        messageId: 'm1',
        fraction: 0.2,
        shareGrantId: 'grant-1',
        shareExpiresAt: expiry,
      );
      final ok = await shared.restore(
        now: fixed.add(const Duration(minutes: 1)),
        currentShareGrantId: 'grant-1',
        isAccessValid: (_) => true,
      );
      expect(ok.canResume, isTrue);

      // Wrong/new grant (old one revoked): content is purged, nothing shown.
      final revoked = await shared.restore(
        now: fixed.add(const Duration(minutes: 2)),
        currentShareGrantId: 'grant-2',
      );
      expect(revoked.status, MozeResumeStatus.accessExpired);
      expect(revoked.plan, isNull);
      expect(revoked.canResume, isFalse);
      expect(shared.cachedEntry, isNull);
      expect(((store['${shared.storageKey}'] as Map)['entry']), isNull);

      // Expiry is enforced even if the caller still holds the same grant id.
      await shared.remember(
        botId: 'a',
        groupId: '',
        threadId: 't1',
        shareGrantId: 'grant-1',
        shareExpiresAt: expiry,
      );
      final expired = await shared.restore(
        now: expiry,
        currentShareGrantId: 'grant-1',
      );
      expect(expired.status, MozeResumeStatus.accessExpired);
      expect(expired.plan, isNull);
      expect(shared.cachedEntry, isNull);

      // Live access check can also withdraw access early.
      await shared.remember(
        botId: 'a',
        groupId: '',
        threadId: 't1',
        shareGrantId: 'grant-1',
        shareExpiresAt: expiry,
      );
      final denied = await shared.restore(
        now: fixed,
        currentShareGrantId: 'grant-1',
        isAccessValid: (_) => false,
      );
      expect(denied.status, MozeResumeStatus.accessExpired);
      expect(shared.cachedEntry, isNull);
    });

    test('shared content cache hides content when relay, grant or time lapses',
        () {
      final cache = MozeSharedGrantCache<String>();
      final expiry = fixed.add(const Duration(seconds: 60));
      cache.publish(
        deviceId: 'phone-1',
        grantId: 'grant-1',
        expiresAt: expiry,
        items: const {'thread-1': 'Shared chat title'},
      );
      expect(
          cache.visible(
              deviceId: 'phone-1',
              grantId: 'grant-1',
              relayAlive: true,
              now: fixed),
          {'thread-1': 'Shared chat title'});
      // Relay drops.
      expect(
          cache.visible(
              deviceId: 'phone-1',
              grantId: 'grant-1',
              relayAlive: false,
              now: fixed),
          isNull);
      expect(cache.hasContent, isFalse);
      expect(cache.length, 0);

      // New grant id invalidates the old cache.
      cache.publish(
        deviceId: 'phone-1',
        grantId: 'grant-1',
        expiresAt: expiry,
        items: const {'thread-1': 'Shared chat title'},
      );
      expect(
          cache.visible(
              deviceId: 'phone-1',
              grantId: 'grant-2',
              relayAlive: true,
              now: fixed),
          isNull);
      expect(cache.hasContent, isFalse);

      // Expiry invalidates and clears.
      cache.publish(
        deviceId: 'phone-1',
        grantId: 'grant-1',
        expiresAt: expiry,
        items: const {'thread-1': 'Shared chat title'},
      );
      expect(
          cache.visible(
              deviceId: 'phone-1',
              grantId: 'grant-1',
              relayAlive: true,
              now: expiry),
          isNull);
      expect(cache.hasContent, isFalse);

      cache.publish(
        deviceId: 'phone-1',
        grantId: 'grant-1',
        expiresAt: expiry,
        items: const {'thread-1': 'Shared chat title'},
      );
      cache.revoke();
      expect(cache.hasContent, isFalse);
    });
  });
}
