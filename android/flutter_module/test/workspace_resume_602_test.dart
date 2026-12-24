import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmausbot_flutter/core/moze_bridge.dart';
import 'package:openmausbot_flutter/workspace_resume.dart';

class _StoreHost {
  final Map<String, Object?> values = <String, Object?>{};
  Completer<void>? loadGate;
  bool failSave = false;
  final List<String> calls = <String>[];

  Future<Object?> onCall(MethodCall call) async {
    calls.add(call.method);
    final raw = call.arguments is Map
        ? Map<String, Object?>.from(call.arguments as Map)
        : const <String, Object?>{};
    switch (call.method) {
      case 'getWidgetState':
        if (loadGate != null) await loadGate!.future;
        final value = values['${raw['key']}'];
        return value == null
            ? null
            : jsonDecode(jsonEncode(value)) as Map<String, Object?>;
      case 'saveWidgetState':
        if (failSave) throw PlatformException(code: 'disk_full');
        values['${raw['key']}'] =
            jsonDecode(jsonEncode(raw['state'])) as Object?;
        return null;
      default:
        throw MissingPluginException(call.method);
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final fixed = DateTime.utc(2026, 12, 19, 13);
  late _StoreHost host;

  setUp(() {
    host = _StoreHost();
    MozeWorkspaceResumeStore.resetForTesting();
    MozeWorkspaceResumeStore.clock = () => fixed;
    messenger.setMockMethodCallHandler(mozeFrontendChannel, host.onCall);
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(mozeFrontendChannel, null);
    MozeWorkspaceResumeStore.resetForTesting();
  });

  group('602 items 08-11: workspace resume regressions', () {
    test('storage key derivation separates workspace and user scope and stays widget-store safe',
        () {
      final local = MozeWorkspaceResumeStore.storageKeyFor('local');
      final other = MozeWorkspaceResumeStore.storageKeyFor('mac:studio');
      final otherUser =
          MozeWorkspaceResumeStore.storageKeyFor('local', userKey: 'user-b');
      expect(local, isNot(other));
      expect(local, isNot(otherUser));
      for (final key in [local, other, otherUser]) {
        expect(key, matches(RegExp(r'^[A-Za-z0-9_-]{1,80}$')));
        expect(key.length, lessThanOrEqualTo(80));
        expect(key, startsWith('moze_resume_'));
      }
    });

    test('legacy id+fraction record loads, round-trips unchanged and never stores draft or credentials',
        () async {
      final key = MozeWorkspaceResumeStore.storageKeyFor('local');
      host.values[key] = {
        'v': 1,
        'workspace': 'local',
        'entry': {
          'workspace': 'local',
          'botId': 'bot-synth',
          'groupId': '',
          'threadId': 'thread-synth',
          'messageId': 'msg-21',
          'fraction': 0.375,
          'savedAt': fixed.millisecondsSinceEpoch,
        },
      };
      final controller = MozeWorkspaceResumeController(clock: () => fixed);
      final decision = await controller.restoreFor('local');
      expect(decision.outcome, MozeRestoreOutcome.resume);
      expect(decision.plan!.entry.messageId, 'msg-21');
      expect(decision.plan!.entry.fraction, 0.375);
      expect(decision.plan!.restoresDraftText, isFalse);
      expect(decision.plan!.autoSendsDraft, isFalse);
      // Saving again keeps the same strict record keys.
      final saved = await controller.recordLeave(
        scene: const MozeLiveScene(
          scope: 'local',
          botId: 'bot-synth',
          threadId: 'thread-synth',
          messageId: 'msg-21',
          fraction: 0.375,
        ),
      );
      expect(saved.saved, isTrue);
      final raw = host.values[key] as Map;
      final entry = raw['entry'] as Map;
      expect(entry.keys.toSet(), {
        'workspace',
        'botId',
        'groupId',
        'threadId',
        'messageId',
        'fraction',
        'savedAt',
      });
      expect(jsonEncode(raw), isNot(contains('draft')));
      expect(jsonEncode(raw), isNot(contains('token')));
    });

    test('five save/restore cycles keep the exact anchor and failed saves keep the previous scene',
        () async {
      var scene = const MozeLiveScene(
        scope: 'local',
        botId: 'bot-synth',
        threadId: 'thread-synth',
        messageId: 'msg-21',
        fraction: 0.512,
      );
      double? lastFraction;
      for (var i = 1; i <= 5; i++) {
        final controller = MozeWorkspaceResumeController(
          clock: () => fixed,
          activeScopeProvider: () => 'local',
          liveSceneProvider: () => scene,
        );
        controller.setActiveScope('local');
        // onReadingPosition updates the latest reading; live scene has no
        // explicit anchor/fraction until the chat reports one.
        controller.noteReadingAnchor('msg-21', 0.512, scope: 'local');
        scene = MozeLiveScene(
          scope: 'local',
          botId: 'bot-synth',
          threadId: 'thread-synth',
          messageId: 'msg-21',
          fraction: lastFraction ?? 0.512,
        );
        final saved = await controller.onBackground();
        expect(saved.status, MozeSceneSaveStatus.saved, reason: 'cycle $i');
        expect(controller.clockNowMs, fixed.millisecondsSinceEpoch);
        // Restart in a fresh isolate-like controller.
        MozeWorkspaceResumeStore.resetForTesting();
        MozeWorkspaceResumeStore.clock = () => fixed;
        final reopened = MozeWorkspaceResumeController(clock: () => fixed);
        final restored = await reopened.restoreFor('local');
        expect(restored.canResume, isTrue, reason: 'cycle $i');
        expect(restored.plan!.entry.messageId, 'msg-21', reason: 'cycle $i');
        expect(restored.plan!.entry.threadId, 'thread-synth');
        lastFraction = restored.plan!.entry.fraction;
        expect(lastFraction, closeTo(0.512, 0.0001));
      }
      // Saving failure keeps the previous persisted entry untouched.
      final key = MozeWorkspaceResumeStore.storageKeyFor('local');
      final before = jsonEncode(host.values[key]);
      final failing = MozeWorkspaceResumeController(
        clock: () => fixed,
        activeScopeProvider: () => 'local',
        liveSceneProvider: () => const MozeLiveScene(
          scope: 'local',
          botId: 'bot-synth',
          threadId: 'thread-other',
          messageId: 'msg-99',
          fraction: 0.2,
        ),
      );
      failing.setActiveScope('local');
      host.failSave = true;
      final failed = await failing.recordLeave();
      expect(failed.status, MozeSceneSaveStatus.failed);
      expect(jsonEncode(host.values[key]), before);
    });

    test('old passive restore completing late is superseded by manual choice, explicit target, newer input and scope change; explicit target wins',
        () async {
      final store = MozeWorkspaceResumeStore.forWorkspace('local');
      await store.tryRemember(
        botId: 'bot-synth',
        groupId: '',
        threadId: 'thread-synth',
        messageId: 'msg-12',
        fraction: 0.4,
        now: fixed,
      );
      MozeWorkspaceResumeStore.resetForTesting();
      MozeWorkspaceResumeStore.clock = () => fixed;

      Future<MozeRestoreResult> staleRestore(
          void Function(MozeWorkspaceResumeController c) interrupt) async {
        MozeWorkspaceResumeStore.resetForTesting();
        MozeWorkspaceResumeStore.clock = () => fixed;
        final controller = MozeWorkspaceResumeController(clock: () => fixed);
        controller.setActiveScope('local');
        host.loadGate = Completer<void>();
        final pending = controller.restoreFor('local');
        await Future<void>.delayed(Duration.zero);
        interrupt(controller);
        host.loadGate!.complete();
        host.loadGate = null;
        return pending;
      }

      final manual = await staleRestore((c) => c.noteManualChoice(scope: 'local'));
      expect(manual.outcome, MozeRestoreOutcome.supersededByManualChoice);
      expect(manual.canResume, isFalse);

      final explicit =
          await staleRestore((c) => c.noteExplicitTarget(scope: 'local'));
      expect(explicit.outcome, MozeRestoreOutcome.supersededByExplicitTarget);
      expect(explicit.canResume, isFalse);

      final input = await staleRestore((c) => c.noteNewerInput(scope: 'local'));
      expect(input.outcome, MozeRestoreOutcome.supersededByNewerInput);
      expect(input.canResume, isFalse);

      final scope = await staleRestore((c) => c.setActiveScope('mac:studio'));
      expect(scope.outcome, MozeRestoreOutcome.scopeChanged);
      expect(scope.canResume, isFalse);

      // Explicit target routes pending and the explicit restore is not fenced
      // by the pending-explicit guard.
      final controller = MozeWorkspaceResumeController(clock: () => fixed);
      controller.setActiveScope('local');
      controller.noteExplicitTarget(scope: 'local');
      expect(controller.hasPendingExplicit, isTrue);
      final passive = await controller.restoreFor('local');
      expect(passive.outcome, MozeRestoreOutcome.supersededByExplicitTarget);
      final routed = await controller.restoreFor('local', explicit: true);
      expect(routed.outcome, MozeRestoreOutcome.resume);
      expect(routed.plan!.entry.messageId, 'msg-12');
      expect(controller.hasPendingExplicit, isFalse);
    });

    test('revoked or expired shared grant never resumes old content', () async {
      final expiry = fixed.add(const Duration(minutes: 5));
      final store = MozeWorkspaceResumeStore.forWorkspace('mac:studio');
      await store.tryRemember(
        deviceId: 'studio',
        botId: 'assistant',
        groupId: '',
        threadId: 'thread-shared',
        messageId: 'msg-shared',
        fraction: 0.5,
        now: fixed,
        shareGrantId: 'grant-1',
        shareExpiresAt: expiry,
      );
      MozeWorkspaceResumeStore.resetForTesting();
      MozeWorkspaceResumeStore.clock = () => fixed;
      final controller = MozeWorkspaceResumeController(
        clock: () => fixed,
        liveGrantProvider: () => 'grant-2',
      );
      final revoked = await controller.restoreFor('mac:studio');
      expect(revoked.outcome, MozeRestoreOutcome.accessExpired);
      expect(revoked.plan, isNull);
      expect(store.cachedEntry, isNull);
      expect(controller.shouldShowContinue('mac:studio'), isFalse);
      // Stored entry was purged from the host store.
      final key = MozeWorkspaceResumeStore.storageKeyFor('mac:studio');
      final raw = host.values[key] as Map;
      expect(raw['entry'], isNull);
    });
  });
}
