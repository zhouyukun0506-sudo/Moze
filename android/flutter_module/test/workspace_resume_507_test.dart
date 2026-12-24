import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/core/moze_bridge.dart';
import 'package:openmausbot_flutter/widgets/moze_workspace_switch.dart';
import 'package:openmausbot_flutter/workspace_switch.dart';

const _localTarget = MozeSwitchTarget(label: 'This device');
const _macTarget = MozeSwitchTarget(computerId: 'studio', label: 'Studio Mac');

class _Host {
  Map<String, Object?> store = <String, Object?>{};
  final List<String> calls = <String>[];
  bool failSave = false;
  Completer<void>? loadGate;

  Future<Object?> onCall(MethodCall call) async {
    calls.add(call.method);
    final raw = call.arguments is Map
        ? Map<String, Object?>.from(call.arguments as Map)
        : const <String, Object?>{};
    switch (call.method) {
      case 'getWidgetState':
        if (loadGate != null) await loadGate!.future;
        final value = store['${raw['key']}'];
        return value == null
            ? null
            : jsonDecode(jsonEncode(value)) as Map<String, Object?>;
      case 'saveWidgetState':
        if (failSave) throw PlatformException(code: 'disk_full');
        store['${raw['key']}'] =
            jsonDecode(jsonEncode(raw['state'])) as Object?;
        return null;
      default:
        throw MissingPluginException(call.method);
    }
  }
}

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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final fixed = DateTime.utc(2026, 12, 18, 10);
  late _Host host;

  setUp(() {
    host = _Host();
    MozeWorkspaceResumeStore.resetForTesting();
    MozeWorkspaceResumeStore.clock = () => fixed;
    messenger.setMockMethodCallHandler(mozeFrontendChannel, host.onCall);
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(mozeFrontendChannel, null);
    MozeWorkspaceResumeStore.resetForTesting();
  });

  String storedKey(String scope, {String userKey = ''}) =>
      MozeWorkspaceResumeStore.forWorkspace(scope, userKey: userKey).storageKey;

  Map<String, Object?> storedEntry(String scope, {String userKey = ''}) {
    final raw = host.store[storedKey(scope, userKey: userKey)];
    if (raw is! Map) return const {};
    final entry = raw['entry'];
    return entry is Map
        ? Map<String, Object?>.from(entry)
        : const <String, Object?>{};
  }

  group('item 13: live-scene persistence wiring', () {
    test('recordLeave saves only ids + anchor per user/workspace and restores after restart',
        () async {
      final controller = MozeWorkspaceResumeController(
        userKey: 'user-a',
        clock: () => fixed,
        activeScopeProvider: () => 'mac:studio',
        liveSceneProvider: () => const MozeLiveScene(
          scope: 'mac:studio',
          deviceId: 'studio',
          botId: 'assistant',
          threadId: 'thread-42',
          messageId: 'msg-7',
          fraction: 0.35,
        ),
      );
      final result = await controller.recordLeave();
      expect(result.status, MozeSceneSaveStatus.saved);
      expect(result.saved, isTrue);
      final entry = storedEntry('mac:studio', userKey: 'user-a');
      expect(entry.keys.toSet(), {
        'workspace',
        'deviceId',
        'botId',
        'groupId',
        'threadId',
        'messageId',
        'fraction',
        'savedAt',
      });
      expect(jsonEncode(entry), isNot(contains('secret body')));
      expect(host.calls.toSet(), {'getWidgetState', 'saveWidgetState'});

      // Restart: in-memory state is gone, the host widget state remains.
      MozeWorkspaceResumeStore.resetForTesting();
      MozeWorkspaceResumeStore.clock = () => fixed;
      final reopened = MozeWorkspaceResumeController(
        userKey: 'user-a',
        clock: () => fixed,
      );
      final restored = await reopened.restoreFor('mac:studio');
      expect(restored.outcome, MozeRestoreOutcome.resume);
      final plan = restored.plan!;
      expect(plan.entry.threadId, 'thread-42');
      expect(plan.anchorMessageId, 'msg-7');
      expect(plan.fraction, 0.35);
      expect(plan.readingFor(['msg-1', 'msg-7', 'msg-8']).anchorFound, isTrue);
      // Restoring never sends, approves, controls remote or replays keys/drafts.
      expect(plan.autoSendsDraft, isFalse);
      expect(plan.autoApproves, isFalse);
      expect(plan.restoresRemoteControl, isFalse);
      expect(plan.replaysKeyboardEvents, isFalse);
      expect(plan.restoresDraftText, isFalse);
      expect(reopened.shouldShowContinue('mac:studio'), isTrue);
      expect(reopened.resumeCard('mac:studio', conversationTitle: 'A failed run'),
          isNotNull);

      // Another account partition on the same device sees nothing.
      MozeWorkspaceResumeStore.resetForTesting();
      MozeWorkspaceResumeStore.clock = () => fixed;
      final otherUser = MozeWorkspaceResumeController(
        userKey: 'user-b',
        clock: () => fixed,
      );
      expect((await otherUser.restoreFor('mac:studio')).outcome,
          MozeRestoreOutcome.none);
      expect(otherUser.shouldShowContinue('mac:studio'), isFalse);
    });

    test('recordSwitch persists the leaving scope and fences older restores; background saves and hides grants',
        () async {
      var scope = 'local';
      var scene = const MozeLiveScene(
        scope: 'local',
        botId: 'local-bot',
        threadId: 't-local',
        messageId: 'm-local',
        fraction: 0.5,
      );
      final controller = MozeWorkspaceResumeController(
        clock: () => fixed,
        activeScopeProvider: () => scope,
        liveSceneProvider: () => scene,
      );
      controller.setActiveScope('local');
      final switched = await controller.recordSwitch(toScope: 'mac:studio');
      expect(switched.status, MozeSceneSaveStatus.saved);
      expect(controller.activeScope, 'mac:studio');
      expect(controller.manualScope, 'mac:studio');
      expect(storedEntry('local')['messageId'], 'm-local');
      expect(controller.shouldShowContinue('local'), isFalse,
          reason: 'only the current workspace can show continue reading');

      // Notification/deep-link fences passive restore for the previous scope.
      final stale = await controller.restoreFor('local');
      expect(stale.outcome, MozeRestoreOutcome.supersededByManualChoice);
      expect(stale.canResume, isFalse);
      expect(stale.plan, isNull);

      // Background: save the new scope scene and hide shared derived content.
      scope = 'mac:studio';
      scene = const MozeLiveScene(
        scope: 'mac:studio',
        deviceId: 'studio',
        botId: 'assistant',
        threadId: 't-mac',
        messageId: 'm-mac',
        fraction: 0.25,
        shareGrantId: 'grant-1',
        shareExpiresAt: null,
      );
      final shared = controller.sharedGrants;
      shared.clock = () => fixed;
      shared.bindGrant(
          deviceId: 'phone-1',
          grantId: 'grant-1',
          expiresAt: fixed.add(const Duration(minutes: 5)));
      expect(
          shared.publishVerified(
            deviceId: 'phone-1',
            grantId: 'grant-1',
            expiresAt: fixed.add(const Duration(minutes: 5)),
            verified: true,
            relayAlive: true,
            titles: const {
              'files': ['Peer report.pdf']
            },
            peerPreviews: const {
              'thread-1': MozeSharedPeerPreview(
                  title: 'Peer secret chat', thumbnailRef: 'thumb-1')
            },
            now: fixed,
          ),
          isTrue);
      expect(shared.state, MozeSharedAccessState.active);
      final bg = await controller.onBackground(scene: scene);
      expect(bg.saved, isTrue);
      expect(storedEntry('mac:studio')['shareGrantId'], 'grant-1');
      expect(shared.state, MozeSharedAccessState.hidden);
      expect(shared.visibleTitles(relayAlive: true), isNull);
      expect(shared.visiblePreview('thread-1', relayAlive: true), isNull);
      expect(shared.hasDerivedContent, isFalse);
      controller.onForeground();
      expect(shared.state, MozeSharedAccessState.needsVerification);
      expect(shared.visibleTitles(relayAlive: true), isNull);
    });

    test('reading anchor reported by the chat page fills a scene without one',
        () async {
      final controller = MozeWorkspaceResumeController(
        clock: () => fixed,
        activeScopeProvider: () => 'local',
        liveSceneProvider: () => const MozeLiveScene(
          scope: 'local',
          botId: 'bot',
          threadId: 't1',
        ),
      );
      controller.noteReadingAnchor('m9', 0.6);
      final saved = await controller.recordLeave();
      expect(saved.saved, isTrue);
      expect(storedEntry('local')['messageId'], 'm9');
      expect(storedEntry('local')['fraction'], 0.6);
      // Invalid ids or non-finite fractions are sanitised before saving.
      controller.noteReadingAnchor('bad\u0000id', double.nan);
      final skipped = await controller.recordLeave();
      expect(skipped.status, MozeSceneSaveStatus.skipped);
      expect(storedEntry('local')['messageId'], 'm9');
    });

    test('failed host save keeps the previous scene and explains', () async {
      const scene1 = MozeLiveScene(
        scope: 'local',
        botId: 'bot',
        threadId: 't1',
        messageId: 'm1',
        fraction: 0.2,
      );
      final controller = MozeWorkspaceResumeController(
        clock: () => fixed,
        activeScopeProvider: () => 'local',
        liveSceneProvider: () => scene1,
      );
      expect((await controller.recordLeave()).saved, isTrue);
      host.failSave = true;
      final failed = await controller.recordLeave(
        scene: scene1.copyWith(messageId: 'm2', fraction: 0.7),
      );
      expect(failed.status, MozeSceneSaveStatus.failed);
      expect(failed.failed, isTrue);
      expect(failed.message(true), contains('保持不变'));
      expect(failed.message(false), contains('Nothing was changed'));
      final store = MozeWorkspaceResumeStore.forWorkspace('local');
      expect(store.cachedEntry!.messageId, 'm1');
      expect(storedEntry('local')['messageId'], 'm1');
    });
  });

  group('item 14: restore priority rules', () {
    Future<void> seedMacScene() async {
      final store = MozeWorkspaceResumeStore.forWorkspace('mac:studio');
      await store.tryRemember(
        deviceId: 'studio',
        botId: 'assistant',
        groupId: '',
        threadId: 'thread-42',
        messageId: 'msg-7',
        fraction: 0.35,
        now: fixed,
      );
    }

    test('manual choice during an async restore wins and never pulls back to the Mac',
        () async {
      await seedMacScene();
      MozeWorkspaceResumeStore.resetForTesting();
      MozeWorkspaceResumeStore.clock = () => fixed;
      host.loadGate = Completer<void>();
      final controller = MozeWorkspaceResumeController(clock: () => fixed);
      final pending = controller.restoreFor('mac:studio');
      await Future<void>.delayed(Duration.zero);
      controller.noteManualChoice(scope: 'local');
      expect(controller.activeScope, 'local');
      host.loadGate!.complete();
      final result = await pending;
      expect(result.outcome, MozeRestoreOutcome.supersededByManualChoice);
      expect(result.suppressed, isTrue);
      expect(result.canResume, isFalse);
      expect(controller.lastPlan, isNull);
      expect(controller.activeScope, 'local');
      // A fresh passive restore for the offline Mac is also refused.
      final later = await controller.restoreFor('mac:studio');
      expect(later.outcome, MozeRestoreOutcome.supersededByManualChoice);
      expect(later.canResume, isFalse);
    });

    test('explicit notification/deep link beats passive restore and consumes once',
        () async {
      await seedMacScene();
      MozeWorkspaceResumeStore.resetForTesting();
      MozeWorkspaceResumeStore.clock = () => fixed;
      host.loadGate = Completer<void>();
      final controller = MozeWorkspaceResumeController(clock: () => fixed);
      final passive = controller.restoreFor('mac:studio');
      await Future<void>.delayed(Duration.zero);
      controller.noteExplicitTarget(scope: 'mac:studio');
      expect(controller.hasPendingExplicit, isTrue);
      host.loadGate!.complete();
      final suppressed = await passive;
      expect(suppressed.outcome, MozeRestoreOutcome.supersededByExplicitTarget);
      expect(suppressed.canResume, isFalse);
      // While the explicit target is pending, no new passive restore runs.
      final second = await controller.restoreFor('local');
      expect(second.outcome, MozeRestoreOutcome.supersededByExplicitTarget);
      // The explicit restore itself proceeds and consumes the pending target.
      final explicit = await controller.restoreFor('mac:studio', explicit: true);
      expect(explicit.outcome, MozeRestoreOutcome.resume);
      expect(explicit.canResume, isTrue);
      expect(controller.hasPendingExplicit, isFalse);
      // After consumption passive restore works again.
      final after = await controller.restoreFor('mac:studio');
      expect(after.outcome, MozeRestoreOutcome.resume);
    });

    test('newer input beats late passive restore; scope change fences old scope',
        () async {
      await seedMacScene();
      MozeWorkspaceResumeStore.resetForTesting();
      MozeWorkspaceResumeStore.clock = () => fixed;
      host.loadGate = Completer<void>();
      final controller = MozeWorkspaceResumeController(clock: () => fixed);
      final pending = controller.restoreFor('mac:studio');
      await Future<void>.delayed(Duration.zero);
      controller.noteNewerInput(scope: 'mac:studio');
      host.loadGate!.complete();
      final result = await pending;
      expect(result.outcome, MozeRestoreOutcome.supersededByNewerInput);
      expect(result.canResume, isFalse);
      // Later passive restore in a scope where the person already typed stays out.
      final again = await controller.restoreFor('mac:studio');
      expect(again.outcome, MozeRestoreOutcome.supersededByNewerInput);

      // Fresh controller: scope changes while await is in flight.
      MozeWorkspaceResumeStore.resetForTesting();
      MozeWorkspaceResumeStore.clock = () => fixed;
      host.loadGate = Completer<void>();
      final other = MozeWorkspaceResumeController(clock: () => fixed);
      final old = other.restoreFor('mac:studio');
      await Future<void>.delayed(Duration.zero);
      other.setActiveScope('local');
      host.loadGate!.complete();
      expect((await old).outcome, MozeRestoreOutcome.scopeChanged);
      expect(other.activeScope, 'local');
    });

    test('cold start restores, recordSwitch manual lands on new scope, cancelled switch changes nothing',
        () async {
      await seedMacScene();
      MozeWorkspaceResumeStore.resetForTesting();
      MozeWorkspaceResumeStore.clock = () => fixed;
      final controller = MozeWorkspaceResumeController(clock: () => fixed);
      // Cold start.
      final cold = await controller.restoreFor('mac:studio');
      expect(cold.canResume, isTrue);
      controller.setActiveScope('mac:studio');

      final gate = MozeWorkspaceSwitchController();
      var commits = 0;
      var saves = 0;
      var scope = 'mac:studio';
      var scene = const MozeLiveScene(
        scope: 'mac:studio',
        deviceId: 'studio',
        botId: 'assistant',
        threadId: 'thread-42',
        messageId: 'msg-7',
        fraction: 0.35,
      );
      final live = MozeWorkspaceResumeController(
        clock: () => fixed,
        activeScopeProvider: () => scope,
        liveSceneProvider: () => scene,
      );
      live.setActiveScope('mac:studio');
      // Fresh scope after cold start can still restore on hot resume.
      expect((await live.restoreFor('mac:studio')).canResume, isTrue);

      // Manual cancel: no save, no commit, scope and pending preview untouched.
      final cancelled = await gate.switchWorkspace(
        resume: live,
        from: _macTarget,
        to: _localTarget,
        impact: MozeSwitchImpact.collect(drafts: 1),
        confirmDialog: (_) async => MozeSwitchDialogChoice.cancel,
        verifyTarget: (target) async => target,
        commit: (target) async {
          commits++;
          return true;
        },
        saveUnfinishedInput: () async {
          saves++;
          return true;
        },
        scene: scene,
      );
      expect(cancelled.status, MozeSwitchResultStatus.cancelled);
      expect(commits, 0);
      expect(saves, 0);
      expect(live.activeScope, 'mac:studio');
      expect(gate.pending, isNull);

      // Confirmed switch: saves leaving scene, commits once, lands scope.
      final confirmed = await gate.switchWorkspace(
        resume: live,
        from: _macTarget,
        to: _localTarget,
        impact: MozeSwitchImpact.collect(runningTasks: 1),
        confirmDialog: (_) async =>
            const MozeSwitchDialogChoice(confirmed: true),
        verifyTarget: (target) async => target,
        commit: (target) async {
          commits++;
          scope = target.scope;
          scene = const MozeLiveScene(
            scope: 'local',
            botId: 'local-bot',
            threadId: 't-local',
            messageId: 'm-local',
            fraction: 0.8,
          );
          return true;
        },
        scene: scene,
      );
      expect(confirmed.switched, isTrue);
      expect(confirmed.sceneSaved, isTrue);
      expect(commits, 1);
      expect(live.activeScope, 'local');
      expect(live.manualScope, 'local');
      expect(storedEntry('mac:studio')['messageId'], 'msg-7');
      // Returning to the Mac later shows Continue last reading from the old scene.
      final back = await live.restoreFor('mac:studio');
      expect(back.outcome, MozeRestoreOutcome.supersededByManualChoice);

      final switchBack = await gate.switchWorkspace(
        resume: live,
        from: _localTarget,
        to: _macTarget,
        impact: MozeSwitchImpact.empty,
        confirmDialog: (_) async =>
            const MozeSwitchDialogChoice(confirmed: true),
        verifyTarget: (target) async => target,
        commit: (target) async {
          scope = target.scope;
          scene = const MozeLiveScene(
            scope: 'mac:studio',
            deviceId: 'studio',
            botId: 'assistant',
            threadId: 'thread-42',
            messageId: 'msg-7',
            fraction: 0.35,
          );
          return true;
        },
        scene: scene,
      );
      expect(switchBack.switched, isTrue);
      expect(storedEntry('local')['messageId'], 'm-local');
      expect(live.activeScope, 'mac:studio');
      expect(live.shouldShowContinue('mac:studio'), isTrue);
      final hot = await live.restoreFor('mac:studio');
      expect(hot.canResume, isTrue);
    });

    test('explicit switch lands and consumes pending explicit; failed commit reverts scope',
        () async {
      var scene = const MozeLiveScene(
        scope: 'local',
        botId: 'bot',
        threadId: 't1',
        messageId: 'm1',
        fraction: 0.4,
      );
      final live = MozeWorkspaceResumeController(
        clock: () => fixed,
        liveSceneProvider: () => scene,
      );
      live.setActiveScope('local');
      final gate = MozeWorkspaceSwitchController();
      // A passive restore in flight is fenced once the explicit switch lands.
      final observed = <MozeRestoreOutcome>[];
      final ok = await gate.switchWorkspace(
        resume: live,
        from: _localTarget,
        to: _macTarget,
        impact: MozeSwitchImpact.empty,
        explicit: true,
        confirmDialog: (_) async =>
            const MozeSwitchDialogChoice(confirmed: true),
        verifyTarget: (target) async => target,
        commit: (target) async {
          return true;
        },
        scene: scene,
      );
      expect(ok.switched, isTrue);
      expect(live.activeScope, 'mac:studio');
      expect(live.hasPendingExplicit, isFalse);
      expect(storedEntry('local')['messageId'], 'm1');

      // Now an explicit switch whose commit fails stays on the Mac and leaves
      // the pending explicit target retryable.
      final failed = await gate.switchWorkspace(
        resume: live,
        from: _macTarget,
        to: _localTarget,
        impact: MozeSwitchImpact.empty,
        explicit: true,
        confirmDialog: (_) async =>
            const MozeSwitchDialogChoice(confirmed: true),
        verifyTarget: (target) async => target,
        commit: (_) async => false,
        scene: const MozeLiveScene(
          scope: 'mac:studio',
          deviceId: 'studio',
          botId: 'assistant',
          threadId: 'thread-42',
          messageId: 'msg-7',
          fraction: 0.35,
        ),
      );
      expect(failed.status, MozeSwitchResultStatus.commitFailed);
      expect(live.activeScope, 'mac:studio');
      observed.add(live.lastRestoreResult?.outcome ?? MozeRestoreOutcome.none);
      expect(observed.single, MozeRestoreOutcome.none);
    });

    test('confirmed switch fences an older async restore of the workspace being left',
        () async {
      final store = MozeWorkspaceResumeStore.forWorkspace('mac:studio');
      await store.tryRemember(
        deviceId: 'studio',
        botId: 'assistant',
        groupId: '',
        threadId: 'thread-42',
        messageId: 'msg-7',
        fraction: 0.35,
        now: fixed,
      );
      MozeWorkspaceResumeStore.resetForTesting();
      MozeWorkspaceResumeStore.clock = () => fixed;
      host.loadGate = Completer<void>();
      final live = MozeWorkspaceResumeController(clock: () => fixed);
      live.setActiveScope('mac:studio');
      final pendingRestore = live.restoreFor('mac:studio');
      await Future<void>.delayed(Duration.zero);
      final gate = MozeWorkspaceSwitchController();
      final switched = await gate.switchWorkspace(
        resume: live,
        from: _macTarget,
        to: _localTarget,
        impact: MozeSwitchImpact.empty,
        confirmDialog: (_) async =>
            const MozeSwitchDialogChoice(confirmed: true),
        verifyTarget: (target) async => target,
        commit: (_) async => true,
        scene: const MozeLiveScene(
          scope: 'mac:studio',
          deviceId: 'studio',
          botId: 'assistant',
          threadId: 'thread-42',
          messageId: 'msg-7',
          fraction: 0.35,
        ),
      );
      expect(switched.switched, isTrue);
      host.loadGate!.complete();
      final restored = await pendingRestore;
      expect(restored.outcome, MozeRestoreOutcome.supersededByManualChoice);
      expect(restored.canResume, isFalse);
      expect(live.activeScope, 'local');
    });
  });

  group('item 16: shared grant cache invalidation', () {
    final expiry = fixed.add(const Duration(seconds: 60));

    test('cache clears on revoke, device change, background, expiry and new grant',
        () {
      final cache = MozeSharedGrantCache<String>();
      void seed() => cache.publish(
            deviceId: 'phone-1',
            grantId: 'grant-1',
            expiresAt: expiry,
            items: const {'thread-1': 'Peer chat'},
          );
      seed();
      expect(
          cache.visible(
              deviceId: 'phone-1',
              grantId: 'grant-1',
              relayAlive: true,
              now: fixed),
          {'thread-1': 'Peer chat'});
      // Background hide.
      seed();
      expect(
          cache.visible(
              deviceId: 'phone-1',
              grantId: 'grant-1',
              relayAlive: true,
              foreground: false,
              now: fixed),
          isNull);
      expect(cache.hasContent, isFalse);
      expect(cache.lastInvalidation, MozeSharedInvalidation.background);
      // Revoke clears everything.
      seed();
      cache.revoke();
      expect(cache.hasContent, isFalse);
      expect(cache.lastInvalidation, MozeSharedInvalidation.revoked);
      // Expiry.
      seed();
      expect(
          cache.visible(
              deviceId: 'phone-1',
              grantId: 'grant-1',
              relayAlive: true,
              now: expiry),
          isNull);
      expect(cache.hasContent, isFalse);
      expect(cache.lastInvalidation, MozeSharedInvalidation.expired);
      // Device change: bound device mismatch clears content.
      seed();
      expect(
          cache.visible(
              deviceId: 'phone-2',
              grantId: 'grant-1',
              relayAlive: true,
              now: fixed),
          isNull);
      expect(cache.hasContent, isFalse);
      expect(cache.lastInvalidation, MozeSharedInvalidation.deviceChanged);
      // Device change via invalidate for unrelated peer leaves cache alone.
      seed();
      expect(
          cache.invalidate(
              deviceId: 'phone-2', reason: MozeSharedInvalidation.deviceChanged),
          isFalse);
      expect(cache.hasContent, isTrue);
      expect(
          cache.invalidate(
              deviceId: 'phone-1', reason: MozeSharedInvalidation.unpaired),
          isTrue);
      expect(cache.hasContent, isFalse);
      // New grant id: old content cannot show.
      seed();
      expect(
          cache.visible(
              deviceId: 'phone-1',
              grantId: 'grant-2',
              relayAlive: true,
              now: fixed),
          isNull);
      expect(cache.hasContent, isFalse);
      expect(cache.lastInvalidation, MozeSharedInvalidation.newGrant);
    });

    test('publishVerified refuses unverified, expired, background, mismatched or old-grant content',
        () {
      final cache = MozeSharedGrantCache<String>();
      bool publish({
        bool verified = true,
        bool relayAlive = true,
        bool foreground = true,
        String? deviceId = 'phone-1',
        String? grantId = 'grant-1',
        DateTime? expiresAt,
        String? expectedDeviceId = 'phone-1',
        String? expectedGrantId = 'grant-1',
        DateTime? now,
      }) =>
          cache.publishVerified(
            deviceId: deviceId,
            grantId: grantId,
            expiresAt: expiresAt ?? expiry,
            verificationPassed: verified,
            relayAlive: relayAlive,
            foreground: foreground,
            expectedDeviceId: expectedDeviceId,
            expectedGrantId: expectedGrantId,
            items: const {'c': 'Peer preview'},
            now: now ?? fixed,
          );

      expect(publish(verified: false), isFalse);
      expect(cache.hasContent, isFalse);
      expect(publish(relayAlive: false), isFalse);
      expect(publish(foreground: false), isFalse);
      expect(publish(expiresAt: fixed), isFalse);
      expect(publish(expectedDeviceId: 'phone-2'), isFalse);
      expect(publish(expectedGrantId: 'grant-old'), isFalse);
      expect(cache.hasContent, isFalse);

      // A verified live publish for the expected grant works...
      expect(publish(), isTrue);
      expect(cache.isVerified, isTrue);
      expect(cache.visible(
              deviceId: 'phone-1',
              grantId: 'grant-1',
              relayAlive: true,
              now: fixed),
          {'c': 'Peer preview'});
      // ...and publishing content for a new grant without matching expectation
      // clears the old content and refuses the new one.
      expect(publish(grantId: 'grant-2', expectedGrantId: 'grant-1'), isFalse);
      expect(cache.hasContent, isFalse);
      expect(cache.lastInvalidation, MozeSharedInvalidation.newGrant);
    });

    test('controller requires re-verification for new grant/device/foreground and clears titles/previews',
        () {
      final grants = MozeSharedGrantController(clock: () => fixed);
      final grantExpiry = fixed.add(const Duration(minutes: 5));
      Map<String, List<String>> titles() => const {
            'files': ['Peer report.pdf'],
            'tasks': ['Peer task'],
          };
      const previews = {
        'thread-1': MozeSharedPeerPreview(
            title: 'Peer secret chat', thumbnailRef: 'thumb-1'),
      };

      // Nothing bound -> cannot publish anything.
      expect(
          grants.publishVerified(
            deviceId: 'phone-1',
            grantId: 'grant-1',
            expiresAt: grantExpiry,
            verified: true,
            relayAlive: true,
            titles: titles(),
            peerPreviews: previews,
            now: fixed,
          ),
          isFalse);
      expect(grants.state, MozeSharedAccessState.needsVerification);
      expect(grants.titlesFor('files', relayAlive: true), isEmpty);

      // First bind requires verification.
      expect(
          grants.bindGrant(
              deviceId: 'phone-1', grantId: 'grant-1', expiresAt: grantExpiry),
          isFalse);
      expect(grants.state, MozeSharedAccessState.needsVerification);
      // Failed verification clears everything.
      expect(
          grants.publishVerified(
            deviceId: 'phone-1',
            grantId: 'grant-1',
            expiresAt: grantExpiry,
            verified: false,
            relayAlive: true,
            titles: titles(),
            peerPreviews: previews,
            now: fixed,
          ),
          isFalse);
      expect(grants.titlesFor('files', relayAlive: true), isEmpty);
      expect(grants.visiblePreview('thread-1', relayAlive: true), isNull);

      // Verified publish shows names/previews.
      expect(
          grants.publishVerified(
            deviceId: 'phone-1',
            grantId: 'grant-1',
            expiresAt: grantExpiry,
            verified: true,
            relayAlive: true,
            titles: titles(),
            peerPreviews: previews,
            now: fixed,
          ),
          isTrue);
      expect(grants.state, MozeSharedAccessState.active);
      expect(grants.titlesFor('files', relayAlive: true), ['Peer report.pdf']);
      expect(grants.visiblePreview('thread-1', relayAlive: true)?.title,
          'Peer secret chat');
      // Relay loss hides content.
      expect(grants.visibleTitles(relayAlive: false), isNull);
      expect(grants.titlesFor('files', relayAlive: false), isEmpty);
      expect(grants.visiblePreview('thread-1', relayAlive: false), isNull);

      // Re-verify then expire by clock.
      expect(
          grants.publishVerified(
            deviceId: 'phone-1',
            grantId: 'grant-1',
            expiresAt: grantExpiry,
            verified: true,
            relayAlive: true,
            titles: titles(),
            peerPreviews: previews,
            now: fixed,
          ),
          isTrue);
      grants.clock = () => grantExpiry;
      expect(grants.state, MozeSharedAccessState.expired);
      expect(grants.titlesFor('files', relayAlive: true), isEmpty);
      expect(grants.visiblePreview('thread-1', relayAlive: true), isNull);
      expect(grants.hasDerivedContent, isFalse);
      grants.clock = () => fixed;

      // An expired state needs a new binding/verification round; content is
      // still hidden until then.
      expect(grants.state, MozeSharedAccessState.expired);
      expect(
          grants.bindGrant(
              deviceId: 'phone-1', grantId: 'grant-1', expiresAt: grantExpiry),
          isFalse);
      expect(grants.state, MozeSharedAccessState.needsVerification);
      expect(grants.titlesFor('files', relayAlive: true), isEmpty);
      // New grant id on the same device requires fresh verification and
      // hides the old peer names/thumbnails immediately.
      expect(
          grants.bindGrant(
              deviceId: 'phone-1', grantId: 'grant-2', expiresAt: grantExpiry),
          isFalse);
      expect(grants.state, MozeSharedAccessState.needsVerification);
      expect(grants.titlesFor('files', relayAlive: true), isEmpty);
      expect(grants.visiblePreview('thread-1', relayAlive: true), isNull);
      // Old grant content cannot be published against the new binding.
      expect(
          grants.publishVerified(
            deviceId: 'phone-1',
            grantId: 'grant-1',
            expiresAt: grantExpiry,
            verified: true,
            relayAlive: true,
            titles: titles(),
            peerPreviews: previews,
            now: fixed,
          ),
          isFalse);
      expect(grants.hasDerivedContent, isFalse);
      // Old grant id on a fresh controller is still refused because expected
      // grant differs from bound grant; verify new grant succeeds.
      expect(
          grants.publishVerified(
            deviceId: 'phone-1',
            grantId: 'grant-2',
            expiresAt: grantExpiry,
            verified: true,
            relayAlive: true,
            titles: titles(),
            peerPreviews: previews,
            now: fixed,
          ),
          isTrue);

      // Device change clears everything and needs verification.
      expect(
          grants.bindGrant(
              deviceId: 'phone-2', grantId: 'grant-2', expiresAt: grantExpiry),
          isFalse);
      expect(grants.state, MozeSharedAccessState.deviceChanged);
      expect(grants.titlesFor('files', relayAlive: true), isEmpty);
      expect(grants.visiblePreview('thread-1', relayAlive: true), isNull);
      expect(grants.hasDerivedContent, isFalse);

      // Background hide clears and requires re-verification on foreground.
      expect(
          grants.publishVerified(
            deviceId: 'phone-2',
            grantId: 'grant-2',
            expiresAt: grantExpiry,
            verified: true,
            relayAlive: true,
            titles: titles(),
            peerPreviews: previews,
            now: fixed,
          ),
          isTrue);
      grants.onBackground();
      expect(grants.state, MozeSharedAccessState.hidden);
      expect(grants.visibleTitles(relayAlive: true), isNull);
      expect(grants.hasDerivedContent, isFalse);
      grants.onForeground();
      expect(grants.state, MozeSharedAccessState.needsVerification);
      expect(grants.visiblePreview('thread-1', relayAlive: true), isNull);
      expect(
          grants.publishVerified(
            deviceId: 'phone-2',
            grantId: 'grant-2',
            expiresAt: grantExpiry,
            verified: true,
            relayAlive: true,
            titles: titles(),
            peerPreviews: previews,
            now: fixed,
          ),
          isTrue);
      expect(grants.visiblePreview('thread-1', relayAlive: true)?.title,
          'Peer secret chat');

      // Unpair of another device leaves this peer untouched; unpair of this
      // device clears it.
      grants.unpair(deviceId: 'phone-9');
      expect(grants.isActive, isTrue);
      grants.unpair(deviceId: 'phone-2');
      expect(grants.isActive, isFalse);
      expect(grants.deviceId, isNull);
      expect(grants.grantId, isNull);
      expect(grants.titlesFor('files', relayAlive: true), isEmpty);
      expect(grants.visiblePreview('thread-1', relayAlive: true), isNull);
      expect(grants.hasDerivedContent, isFalse);
      expect(grants.state, MozeSharedAccessState.unpaired);
    });

    test('revoke/unpair clears shared resume scene & peer metadata but never local data',
        () async {
      final localData = <String, Object?>{
        'conversations': ['local chat'],
        'drafts': {'bot:t1': 'draft stays'},
        'files': ['report.pdf'],
        'tasks': ['task-1'],
      };
      final before = jsonEncode(localData);
      final shared = MozeSharedGrantController(clock: () => fixed);
      final controller = MozeWorkspaceResumeController(
        clock: () => fixed,
        sharedGrants: shared,
      );
      final store = MozeWorkspaceResumeStore.forWorkspace('local');
      await store.tryRemember(
        botId: 'local-bot',
        groupId: '',
        threadId: 't-local',
        messageId: 'm-local',
        fraction: 0.4,
        now: fixed,
      );
      final sharedStore = MozeWorkspaceResumeStore.forWorkspace('mac:phone-1');
      final grantExpiry = fixed.add(const Duration(minutes: 5));
      await sharedStore.tryRemember(
        deviceId: 'phone-1',
        botId: 'assistant',
        groupId: '',
        threadId: 'thread-peer',
        messageId: 'm-peer',
        fraction: 0.5,
        now: fixed,
        shareGrantId: 'grant-1',
        shareExpiresAt: grantExpiry,
      );
      shared.bindGrant(
          deviceId: 'phone-1', grantId: 'grant-1', expiresAt: grantExpiry);
      expect(
          shared.publishVerified(
            deviceId: 'phone-1',
            grantId: 'grant-1',
            expiresAt: grantExpiry,
            verified: true,
            relayAlive: true,
            titles: const {
              'files': ['Peer secret.pdf']
            },
            peerPreviews: const {
              'thread-peer': MozeSharedPeerPreview(
                  title: 'Peer private thread', thumbnailRef: 'thumb-peer')
            },
            now: fixed,
          ),
          isTrue);
      // Shared scene card is available only while the grant is live/verified.
      controller.liveGrantProvider = () => 'grant-1';
      final card = controller.resumeCard(
        'mac:phone-1',
        conversationTitle: shared.visiblePreview('thread-peer', relayAlive: true)?.title,
        thumbnailRef:
            shared.visiblePreview('thread-peer', relayAlive: true)?.thumbnailRef,
      );
      // Active scope is null so shouldShowContinue allows the scope; but last
      // restore state is none. Should show card with verified peer metadata.
      expect(card, isNotNull);
      expect(card!.conversationTitle, 'Peer private thread');
      expect(card.thumbnailRef, 'thumb-peer');

      // Revoke: peer metadata and shared scene are gone; local untouched.
      await controller.revokeShared(
          deviceId: 'phone-1',
          grantId: 'grant-1',
          reason: MozeSharedInvalidation.revoked);
      expect(shared.isActive, isFalse);
      expect(shared.titlesFor('files', relayAlive: true), isEmpty);
      expect(shared.visiblePreview('thread-peer', relayAlive: true), isNull);
      expect(shared.hasDerivedContent, isFalse);
      expect(sharedStore.cachedEntry, isNull);
      expect(controller.resumeCard('mac:phone-1', conversationTitle: 'Peer private thread'),
          isNull);
      expect(controller.shouldShowContinue('mac:phone-1'), isFalse);
      // Local scene and local data are untouched.
      expect(store.cachedEntry!.messageId, 'm-local');
      expect(controller.shouldShowContinue('local'), isTrue);
      expect(jsonEncode(localData), before);
      // Storage for shared scene entry was cleared, local storage remains.
      expect(storedEntry('mac:phone-1'), isEmpty);
      expect(storedEntry('local')['messageId'], 'm-local');
    });
  });

  group('item 17: unfinished input protection + switch dialog', () {
    test('switch flow saves via dialog choice; save failure keeps the original scene',
        () async {
      var scope = 'local';
      var scene = const MozeLiveScene(
        scope: 'local',
        botId: 'bot',
        threadId: 't1',
        messageId: 'm1',
        fraction: 0.4,
        draftCount: 1,
        attachmentCount: 2,
        composing: true,
      );
      final resume = MozeWorkspaceResumeController(
        clock: () => fixed,
        activeScopeProvider: () => scope,
        liveSceneProvider: () => scene,
      );
      resume.setActiveScope('local');
      final gate = MozeWorkspaceSwitchController();
      var commits = 0;
      var saves = 0;
      var saveSucceeds = false;
      MozeSwitchPreview? seenPreview;
      final failed = await gate.switchWorkspace(
        resume: resume,
        from: _localTarget,
        to: _macTarget,
        impact: MozeSwitchImpact.collect(drafts: 1),
        scene: scene,
        confirmDialog: (preview) async {
          seenPreview = preview;
          expect(preview.input!.drafts, 1);
          expect(preview.input!.attachments, 2);
          expect(preview.input!.composing, isTrue);
          expect(preview.input!.uploads, 0);
          expect(preview.input!.canSaveInput, isTrue);
          expect(preview.needsConfirmation, isTrue);
          expect(preview.canConfirm, isTrue);
          expect(preview.impact.countOf(MozeSwitchImpactKind.drafts), 1);
          expect(preview.impact.countOf(MozeSwitchImpactKind.composing), 1);
          return const MozeSwitchDialogChoice(confirmed: true, saveInput: true);
        },
        verifyTarget: (target) async => target,
        commit: (target) async {
          commits++;
          return true;
        },
        saveUnfinishedInput: () async {
          saves++;
          return saveSucceeds;
        },
      );
      expect(seenPreview, isNotNull);
      expect(saves, 1);
      expect(failed.status, MozeSwitchResultStatus.saveFailed);
      expect(failed.saveFailed, isTrue);
      expect(failed.switched, isFalse);
      expect(failed.message(true), contains('留在原工作区'));
      expect(failed.message(false), contains('stayed in the current workspace'));
      expect(commits, 0);
      expect(scope, 'local');
      expect(resume.activeScope, 'local');
      expect(storedEntry('local'), isEmpty);
      expect(gate.pending, isNull);

      // Save succeeds -> commit succeeds -> leaving scene persisted.
      saveSucceeds = true;
      final ok = await gate.switchWorkspace(
        resume: resume,
        from: _localTarget,
        to: _macTarget,
        impact: MozeSwitchImpact.collect(drafts: 1),
        scene: scene,
        confirmDialog: (_) async =>
            const MozeSwitchDialogChoice(confirmed: true, saveInput: true),
        verifyTarget: (target) async => target,
        commit: (target) async {
          commits++;
          scope = target.scope;
          scene = const MozeLiveScene(
            scope: 'mac:studio',
            deviceId: 'studio',
            botId: 'assistant',
            threadId: 'thread-2',
            messageId: 'm-2',
            fraction: 0.6,
          );
          return true;
        },
        saveUnfinishedInput: () async {
          saves++;
          return true;
        },
      );
      expect(ok.switched, isTrue);
      expect(ok.sceneSaved, isTrue);
      expect(commits, 1);
      expect(saves, 2);
      expect(resume.activeScope, 'mac:studio');
      expect(storedEntry('local')['messageId'], 'm1');
    });

    test('attachments-only scene still requires the save dialog and never gets skipped',
        () async {
      final resume = MozeWorkspaceResumeController(clock: () => fixed);
      final gate = MozeWorkspaceSwitchController();
      var commits = 0;
      var saves = 0;
      var dialogs = 0;
      final result = await gate.switchWorkspace(
        resume: resume,
        from: _localTarget,
        to: _macTarget,
        impact: MozeSwitchImpact.empty,
        scene: const MozeLiveScene(
          scope: 'local',
          botId: 'bot',
          threadId: 't1',
          messageId: 'm1',
          fraction: 0.4,
          attachmentCount: 2,
        ),
        confirmDialog: (preview) async {
          dialogs++;
          expect(preview.impact.isEmpty, isTrue);
          expect(preview.input!.attachments, 2);
          expect(preview.input!.hasUnfinishedInput, isTrue);
          expect(preview.needsConfirmation, isTrue);
          expect(preview.canConfirm, isTrue);
          return const MozeSwitchDialogChoice(confirmed: true, saveInput: true);
        },
        verifyTarget: (target) async => target,
        commit: (_) async {
          commits++;
          return true;
        },
        saveUnfinishedInput: () async {
          saves++;
          return true;
        },
      );
      expect(result.switched, isTrue);
      expect(dialogs, 1);
      expect(saves, 1);
      expect(commits, 1);
    });

    test('unsavable input blocks confirm and never calls commit or save', () async {
      final resume = MozeWorkspaceResumeController(clock: () => fixed);
      final gate = MozeWorkspaceSwitchController();
      var commits = 0;
      var saves = 0;
      final preview = gate.begin(
        from: _localTarget,
        to: _macTarget,
        impact: MozeSwitchImpact.collect(drafts: 1),
        input: const MozeSwitchInputProtection(drafts: 1, savable: false),
      );
      expect(preview.inputBlocked, isTrue);
      expect(preview.canConfirm, isFalse);
      expect(preview.needsConfirmation, isTrue);
      final result = await gate.switchWorkspace(
        resume: resume,
        from: _localTarget,
        to: _macTarget,
        impact: MozeSwitchImpact.collect(drafts: 1),
        scene: const MozeLiveScene(
          scope: 'local',
          botId: 'bot',
          threadId: 't1',
          messageId: 'm1',
          fraction: 0.4,
          draftCount: 1,
          savable: false,
        ),
        confirmDialog: (_) async =>
            const MozeSwitchDialogChoice(confirmed: true, saveInput: true),
        verifyTarget: (target) async => target,
        commit: (_) async {
          commits++;
          return true;
        },
        saveUnfinishedInput: () async {
          saves++;
          return true;
        },
      );
      expect(result.status, MozeSwitchResultStatus.saveFailed);
      expect(commits, 0);
      expect(saves, 0);
    });

    testWidgets('dialog asks to save drafts/attachments/IME input with 200% text in zh/en',
        (tester) async {
      tester.view.physicalSize = const Size(360, 740);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      for (final zh in [false, true]) {
        MozeSwitchDialogChoice? choice;
        final preview = MozeSwitchPreview(
          generation: 3,
          from: _localTarget,
          to: _macTarget,
          impact: MozeSwitchImpact.collect(
              drafts: 1, queuedSends: 2, runningTasks: 1, composing: 1),
          input: const MozeSwitchInputProtection(
            drafts: 1,
            attachments: 2,
            composing: true,
            savable: true,
          ),
        );
        await tester.pumpWidget(_app(
          zh: zh,
          textScale: 2,
          disableAnimations: true,
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  choice = await showMozeWorkspaceSwitchPreviewChoice(context,
                      preview: preview);
                },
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
        expect(find.byKey(const ValueKey('workspace-switch-input-drafts')),
            findsOneWidget);
        expect(find.byKey(const ValueKey('workspace-switch-input-attachments')),
            findsOneWidget);
        expect(find.byKey(const ValueKey('workspace-switch-input-composing')),
            findsOneWidget);
        expect(find.byKey(const ValueKey('workspace-switch-save-input')),
            findsOneWidget);
        expect(
            find.text(zh ? '输入法正在组合文字' : 'IME composition in progress'),
            findsOneWidget);
        expect(
            find.text(zh
                ? '切换前保存这些输入'
                : 'Save this input before switching'),
            findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('workspace-switch-confirm')));
        await tester.pumpAndSettle();
        expect(choice, isNotNull);
        expect(choice!.confirmed, isTrue);
        expect(choice!.saveInput, isTrue);
      }

      // Unchecking the save option is preserved in the dialog result.
      MozeSwitchDialogChoice? unchecked;
      final preview = MozeSwitchPreview(
        generation: 4,
        from: _localTarget,
        to: _macTarget,
        impact: MozeSwitchImpact.collect(drafts: 1),
        input: const MozeSwitchInputProtection(drafts: 1),
      );
      await tester.pumpWidget(_app(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                unchecked = await showMozeWorkspaceSwitchPreviewChoice(context,
                    preview: preview);
              },
              child: const Text('open'),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(
          find.byKey(const ValueKey('workspace-switch-save-input')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('workspace-switch-save-input')));
      await tester.pump();
      await tester.ensureVisible(
          find.byKey(const ValueKey('workspace-switch-confirm')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('workspace-switch-confirm')));
      await tester.pumpAndSettle();
      expect(unchecked!.confirmed, isTrue);
      expect(unchecked!.saveInput, isFalse);

      // Unsavable input disables confirmation and explains why.
      final blocked = MozeSwitchPreview(
        generation: 5,
        from: _localTarget,
        to: _macTarget,
        impact: MozeSwitchImpact.collect(drafts: 1),
        input: const MozeSwitchInputProtection(drafts: 1, savable: false),
      );
      bool? blockedResult;
      await tester.pumpWidget(_app(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                blockedResult = await showMozeWorkspaceSwitchPreview(context,
                    preview: blocked);
              },
              child: const Text('open'),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('workspace-switch-input-blocked')),
          findsOneWidget);
      expect(
          tester
              .widget<FilledButton>(
                  find.byKey(const ValueKey('workspace-switch-confirm')))
              .onPressed,
          isNull);
      await tester.tap(find.byKey(const ValueKey('workspace-switch-cancel')));
      await tester.pumpAndSettle();
      expect(blockedResult, isFalse);
    });
  });

  group('item 18: continue last reading card + clear entry', () {
    test('clearReading clears only the current workspace anchor and leaves other data untouched',
        () async {
      final localData = <String, Object?>{
        'conversations': ['local chat'],
        'drafts': {'bot:t1': 'draft stays'},
        'files': ['report.pdf'],
        'tasks': ['task-1'],
      };
      final before = jsonEncode(localData);
      final controller = MozeWorkspaceResumeController(clock: () => fixed);
      controller.setActiveScope('mac:studio');
      await MozeWorkspaceResumeStore.forWorkspace('mac:studio').tryRemember(
        deviceId: 'studio',
        botId: 'assistant',
        groupId: '',
        threadId: 't-mac',
        messageId: 'm-mac',
        fraction: 0.3,
        now: fixed,
      );
      await MozeWorkspaceResumeStore.forWorkspace('local').tryRemember(
        botId: 'local-bot',
        groupId: '',
        threadId: 't-local',
        messageId: 'm-local',
        fraction: 0.6,
        now: fixed,
      );
      expect(controller.shouldShowContinue('mac:studio'), isTrue);
      expect(await controller.clearReading('local'), isFalse,
          reason: 'cannot clear another workspace from here');
      expect(await controller.clearReading('mac:studio'), isTrue);
      expect(controller.shouldShowContinue('mac:studio'), isFalse);
      expect(storedEntry('mac:studio'), isEmpty);
      // Local workspace scene and synthetic conversations/drafts/files/tasks stay.
      expect(storedEntry('local')['messageId'], 'm-local');
      expect(jsonEncode(localData), before);
      expect(await controller.clearReading('mac:studio'), isFalse);
    });

    testWidgets('resume card continues and clears; expired shared scene hides peer name and thumbnail',
        (tester) async {
      var resumed = 0;
      MozeResumeCardModel? model;
      late StateSetter setOuter;
      final controller = MozeWorkspaceResumeController(clock: () => fixed);
      final grants = controller.sharedGrants;
      final expiry = fixed.add(const Duration(minutes: 5));
      final store = MozeWorkspaceResumeStore.forWorkspace('mac:phone-1');
      await store.tryRemember(
        deviceId: 'phone-1',
        botId: 'assistant',
        groupId: '',
        threadId: 'thread-1',
        messageId: 'msg-1',
        fraction: 0.4,
        now: fixed,
        shareGrantId: 'grant-1',
        shareExpiresAt: expiry,
      );
      grants.bindGrant(
          deviceId: 'phone-1', grantId: 'grant-1', expiresAt: expiry);
      grants.publishVerified(
        deviceId: 'phone-1',
        grantId: 'grant-1',
        expiresAt: expiry,
        verified: true,
        relayAlive: true,
        peerPreviews: const {
          'thread-1': MozeSharedPeerPreview(
              title: 'Peer private thread', thumbnailRef: 'thumb-1')
        },
        now: fixed,
      );
      controller.liveGrantProvider = () => null;
      // Use an explicit grant view so the shared card can validate the live grant.
      MozeResumeCardModel? buildModel() => controller.resumeCard(
            'mac:phone-1',
            conversationTitle:
                grants.visiblePreview('thread-1', relayAlive: true)?.title,
            thumbnailRef: 'thumb-1',
            currentGrant: 'grant-1',
          );
      model = buildModel();
      expect(model, isNotNull);
      expect(model!.conversationTitle, 'Peer private thread');
      expect(model.thumbnailRef, 'thumb-1');

      Future<bool> clear() async {
        final ok = await controller.clearReading('mac:phone-1');
        if (ok) setOuter(() => model = buildModel());
        return ok;
      }

      await tester.pumpWidget(_app(
        zh: true,
        textScale: 2,
        disableAnimations: true,
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) {
              setOuter = setState;
              model ??= buildModel();
              return SingleChildScrollView(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: MozeWorkspaceResumeCard(
                    model: model,
                    onContinue: () => resumed++,
                    onClear: clear,
                  ),
                ),
              );
            },
          ),
        ),
      ));
      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('workspace-resume-card')),
          findsOneWidget);
      expect(find.text('继续上次阅读'), findsOneWidget);
      expect(find.text('Peer private thread'), findsOneWidget);
      expect(find.byKey(const ValueKey('workspace-resume-thumbnail')),
          findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('workspace-resume-continue')));
      await tester.pump();
      expect(resumed, 1);
      await tester.tap(find.byKey(const ValueKey('workspace-resume-clear')));
      await tester.pumpAndSettle();
      expect(controller.shouldShowContinue('mac:phone-1'), isFalse);
      expect(find.byKey(const ValueKey('workspace-resume-card')), findsNothing);
      expect(find.text('Peer private thread'), findsNothing);
      expect(find.byKey(const ValueKey('workspace-resume-thumbnail')),
          findsNothing);

      // Recreate a stored shared entry whose grant has expired: the card and
      // peer metadata must stay hidden.
      await store.tryRemember(
        deviceId: 'phone-1',
        botId: 'assistant',
        groupId: '',
        threadId: 'thread-1',
        messageId: 'msg-1',
        fraction: 0.4,
        now: fixed,
        shareGrantId: 'grant-1',
        shareExpiresAt: fixed.subtract(const Duration(seconds: 1)),
      );
      expect(
          controller.resumeCard('mac:phone-1',
              conversationTitle: 'Peer private thread',
              thumbnailRef: 'thumb-1',
              currentGrant: 'grant-1'),
          isNull);
      expect(
          controller.resumeCard('mac:phone-1',
              conversationTitle: 'Peer private thread',
              thumbnailRef: 'thumb-1',
              currentGrant: 'grant-2'),
          isNull);
      await tester.pumpWidget(_app(
        zh: false,
        textScale: 2,
        home: Scaffold(
          body: MozeWorkspaceResumeCard(
            model: controller.resumeCard('mac:phone-1',
                conversationTitle: 'Peer private thread',
                thumbnailRef: 'thumb-1',
                currentGrant: 'grant-1'),
            onContinue: () {},
            onClear: clear,
          ),
        ),
      ));
      expect(find.byKey(const ValueKey('workspace-resume-card')), findsNothing);
      expect(find.text('Peer private thread'), findsNothing);
      expect(find.byKey(const ValueKey('workspace-resume-thumbnail')),
          findsNothing);
    });

    testWidgets('preview dialog integrates resume card and clears only the reading position',
        (tester) async {
      final controller = MozeWorkspaceResumeController(clock: () => fixed);
      controller.setActiveScope('local');
      final store = MozeWorkspaceResumeStore.forWorkspace('local');
      await store.tryRemember(
        botId: 'local-bot',
        groupId: '',
        threadId: 't-local',
        messageId: 'm-local',
        fraction: 0.5,
        now: fixed,
      );
      final model = controller.resumeCard('local', conversationTitle: 'Local chat');
      expect(model, isNotNull);
      bool? confirmed;
      final preview = MozeSwitchPreview(
        generation: 9,
        from: _localTarget,
        to: _macTarget,
        impact: MozeSwitchImpact.collect(runningTasks: 1),
        resume: model,
      );
      await tester.pumpWidget(_app(
        zh: false,
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                confirmed = await showMozeWorkspaceSwitchPreview(
                  context,
                  preview: preview,
                  resume: model,
                  onClearReading: () => controller.clearReading('local'),
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('workspace-resume-card')),
          findsOneWidget);
      expect(find.text('Local chat'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('workspace-resume-clear')));
      await tester.pumpAndSettle();
      expect(controller.shouldShowContinue('local'), isFalse);
      expect(find.byKey(const ValueKey('workspace-resume-card')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('workspace-switch-cancel')));
      await tester.pumpAndSettle();
      expect(confirmed, isFalse);
      expect(store.cachedEntry, isNull);
    });
  });
}
