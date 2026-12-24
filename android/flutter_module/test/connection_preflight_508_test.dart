import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:openmausbot_flutter/connection_preflight.dart';
import 'package:openmausbot_flutter/connection_retry.dart';

class _FakeScheduler {
  final List<({Duration delay, void Function() callback})> pending = [];
  int nextId = 0;
  final Map<int, void Function()> active = {};

  Object schedule(Duration delay, void Function() callback) {
    final id = nextId++;
    pending.add((delay: delay, callback: () {
      active.remove(id);
      callback();
    }));
    active[id] = pending.last.callback;
    return id;
  }

  void cancel(Object token) {
    active.remove(token as int);
  }

  void fireLast() {
    final entry = pending.removeLast();
    entry.callback();
  }

  void fireAll() {
    while (pending.isNotEmpty) {
      pending.removeAt(0).callback();
    }
  }
}

void main() {
  final now = DateTime.utc(2026, 12, 18, 12);
  group('connection preflight', () {
    test('parses only fixed categories and drops sensitive extras', () {
      final raw = <String, Object?>{
        'checkedAt': now.millisecondsSinceEpoch,
        'durationMs': 84,
        'address': 'https://192.168.99.5:19010',
        'token': 'secret-token',
        'fingerprint': 'a' * 64,
        'steps': [
          {
            'phase': 'host',
            'state': 'confirmed',
            'code': 'reachable',
            'durationMs': 20,
            'message': 'raw /private/path',
          },
          {
            'phase': 'identity',
            'state': 'confirmed',
            'code': 'certificate_pinned',
            'durationMs': 12,
          },
          {
            'phase': 'pairing',
            'state': 'confirmed',
            'code': 'pairing_valid',
            'durationMs': 18,
          },
          {
            'phase': 'capabilities',
            'state': 'confirmed',
            'code': 'capabilities_partial',
            'durationMs': 34,
          },
          {'phase': 'unknown-phase', 'state': 'confirmed'},
        ],
        'capabilities': {
          'workspace': {'grant': 'allowed', 'available': 'available'},
          'files': {
            'grant': 'unknown',
            'available': 'unverified',
            'reason': 'not_checked'
          },
          'desktop': {
            'grant': 'allowed',
            'available': 'unavailable',
            'reason': 'screen_recording_missing'
          },
        },
      };
      final report = MozeConnectionPreflight.fromBridge(raw, clock: () => now);
      expect(report.checkedAt.millisecondsSinceEpoch,
          now.millisecondsSinceEpoch);
      expect(report.totalDurationMs, 84);
      expect(report.hostReachable, isTrue);
      expect(report.identityVerified, isTrue);
      expect(report.paired, isTrue);
      expect(report.usable, isFalse);
      expect(report.step(MozePreflightPhase.host).durationMs, 20);
      expect(report.capability(MozeCapabilityKind.workspace).status,
          MozeCapabilityStatus.available);
      expect(report.capability(MozeCapabilityKind.files).status,
          MozeCapabilityStatus.unverified);
      expect(report.capability(MozeCapabilityKind.desktop).status,
          MozeCapabilityStatus.unavailable);
      expect(report.capability(MozeCapabilityKind.desktop).reason,
          MozeCapabilityReason.screenRecordingMissing);
      final text = report.diagnosticText(zh: false);
      expect(text, contains('Desktop: Temporarily unavailable'));
      expect(text, contains('macOS Screen Recording missing'));
      expect(text, contains('84'));
      for (final secret in [
        '192.168.99.5',
        'secret-token',
        'aaaaaaaaaaaaaaaa',
        '/private/path',
      ]) {
        expect(text, isNot(contains(secret)));
      }
      final zh = report.diagnosticText(zh: true);
      expect(zh, contains('缺少 macOS 屏幕录制权限'));
      expect(zh, contains('暂不可用'));
    });

    test('capability grants separate from verification and availability', () {
      final raw = {
        'steps': [
          {'phase': 'host', 'state': 'confirmed', 'code': 'reachable'},
          {'phase': 'identity', 'state': 'unverified', 'code': 'unencrypted'},
          {'phase': 'pairing', 'state': 'notAllowed', 'code': 'pairing_revoked'},
          {'phase': 'capabilities', 'state': 'unavailable', 'code': 'pairing_unavailable'},
        ],
        'capabilities': {
          'workspace': {'grant': 'allowed', 'available': 'unverified'},
          'files': {'grant': 'not_allowed', 'available': 'unknown'},
          'desktop': {'grant': 'allowed', 'available': 'available'},
        },
      };
      final r = MozeConnectionPreflight.fromBridge(raw, clock: () => now);
      expect(r.step(MozePreflightPhase.identity).state,
          MozePreflightState.unverified);
      expect(r.step(MozePreflightPhase.pairing).state,
          MozePreflightState.notAllowed);
      expect(r.capability(MozeCapabilityKind.workspace).status,
          MozeCapabilityStatus.allowedUnverified);
      expect(r.capability(MozeCapabilityKind.files).status,
          MozeCapabilityStatus.notAllowed);
      expect(r.capability(MozeCapabilityKind.desktop).status,
          MozeCapabilityStatus.available);
      expect(r.primaryIssue, MozePreflightPhase.identity);
      expect(MozeCapabilityStatus.allowedUnverified.label(true), '已授权但未验证');
      expect(MozeCapabilityStatus.unavailable.label(true), '暂不可用');
    });

    test('missing or malformed bridge payload stays honest', () {
      final r = MozeConnectionPreflight.fromBridge(null, clock: () => now);
      expect(r.hostReachable, isFalse);
      expect(r.paired, isFalse);
      expect(r.step(MozePreflightPhase.host).code,
          MozePreflightCode.notChecked);
      expect(r.primaryIssue, MozePreflightPhase.host);
    });
  });

  group('pairing failure classification', () {
    test('maps structured codes only and does not guess from legacy text', () {
      expect(MozePairingFailure.fromCode('pairing_network_unavailable').kind,
          MozePairingFailureKind.networkUnavailable);
      expect(MozePairingFailure.fromCode('pairing_code_expired').kind,
          MozePairingFailureKind.codeExpired);
      expect(MozePairingFailure.fromCode('pairing_code_used').kind,
          MozePairingFailureKind.codeAlreadyUsed);
      expect(MozePairingFailure.fromCode('pairing_code_wrong').kind,
          MozePairingFailureKind.codeInvalid);
      expect(MozePairingFailure.fromCode('pairing_certificate_changed').kind,
          MozePairingFailureKind.certificateChanged);
      expect(MozePairingFailure.fromCode('pairing_client_too_old').kind,
          MozePairingFailureKind.clientTooOld);
      expect(MozePairingFailure.fromCode('computer_pair_failed').kind,
          MozePairingFailureKind.unknown);
      expect(MozePairingFailure.fromCode('pairing_host_not_found').kind,
          MozePairingFailureKind.hostNotFound);
      expect(MozePairingFailure.fromCode('pairing_bad_qr').kind,
          MozePairingFailureKind.badQr);
      final invalid =
          MozePairingFailure.fromCode('pairing_code_wrong').message(true);
      expect(invalid, contains('无效'));
      expect(invalid, contains('过期'));
      expect(invalid, contains('已被使用'));
      final expired = MozePairingFailure.fromCode('pairing_code_expired');
      expect(expired.actionLabel(false), 'Try QR again');
      expect(expired.message(false), contains('expired'));
      final unknown = MozePairingFailure.fromCode('computer_pair_failed');
      expect(unknown.kind, MozePairingFailureKind.unknown);
      expect(unknown.message(false), isNot(contains('certificate')));
      expect(MozePairingFailure.fromCode('pairing_client_too_old').canRetryScan,
          isFalse);
    });
  });

  group('retry coordinator', () {
    late _FakeScheduler scheduler;
    late MozeConnectionRetryCoordinator retry;
    late DateTime fakeNow;

    setUp(() {
      scheduler = _FakeScheduler();
      fakeNow = now;
      retry = MozeConnectionRetryCoordinator(
        clock: () => fakeNow,
        schedule: scheduler.schedule,
        cancel: scheduler.cancel,
      );
    });

    tearDown(() => retry.dispose());

    test('concurrent requests share one in-flight attempt', () async {
      final gate = Completer<MozeConnectionResult>();
      var calls = 0;
      Future<MozeConnectionResult> attempt() {
        calls++;
        return gate.future;
      }

      final a = retry.request('mac-1', attempt);
      final b = retry.request('mac-1', attempt);
      expect(identical(a, b), isTrue);
      gate.complete(MozeConnectionResult.confirmed);
      expect(await a, MozeConnectionResult.confirmed);
      expect(calls, 1);
      expect(retry.stateFor('mac-1').inFlight, isFalse);
    });

    test('transient failure uses bounded backoff and network switch coalesces',
        () async {
      var calls = 0;
      Future<MozeConnectionResult> attempt() async {
        calls++;
        return MozeConnectionResult.transient;
      }

      await retry.request('mac-1', attempt);
      expect(calls, 1);
      expect(scheduler.pending.single.delay,
          const Duration(milliseconds: 800));
      expect(retry.stateFor('mac-1').waiting, isTrue);
      // Repeated network/lifecycle events keep one timer.
      retry.onNetworkAvailable();
      retry.onNetworkAvailable();
      expect(scheduler.active.length, 1);
      expect(scheduler.pending.last.delay, Duration.zero);
      scheduler.fireLast();
      await Future<void>.delayed(Duration.zero);
      expect(calls, 2);
      expect(scheduler.pending.last.delay,
          const Duration(milliseconds: 1600));
    });

    test('terminal outcomes stop automatic retry', () async {
      for (final (result, reason) in [
        (
          MozeConnectionResult.revoked,
          MozeRetryHaltReason.revoked
        ),
        (
          MozeConnectionResult.identityMismatch,
          MozeRetryHaltReason.identityMismatch
        ),
        (
          MozeConnectionResult.permissionDenied,
          MozeRetryHaltReason.permissionDenied
        ),
      ]) {
        var calls = 0;
        await retry.request('device-$reason', () async {
          calls++;
          return result;
        });
        expect(retry.isHalted('device-$reason'), isTrue);
        expect(retry.stateFor('device-$reason').halted, reason);
        expect(scheduler.active, isEmpty);
        retry.onNetworkAvailable();
        await retry.request('device-$reason', () async {
          calls++;
          return MozeConnectionResult.confirmed;
        });
        expect(calls, 1);
      }
    });

    test('manual disconnect fences a late reply and cancels retry', () async {
      final gate = Completer<MozeConnectionResult>();
      final first = retry.request('mac-1', () => gate.future);
      retry.stop('mac-1', MozeRetryHaltReason.manualDisconnect);
      gate.complete(MozeConnectionResult.transient);
      await first;
      expect(retry.stateFor('mac-1').halted,
          MozeRetryHaltReason.manualDisconnect);
      expect(scheduler.pending, isEmpty);
      retry.onNetworkAvailable();
      expect(scheduler.pending, isEmpty);
    });

    test('background holds retries and foreground resumes once', () async {
      await retry.request('mac-1', () async => MozeConnectionResult.transient);
      final scheduled = scheduler.pending.single;
      retry.onBackground();
      expect(scheduler.active, isEmpty);
      expect(retry.stateFor('mac-1').waiting, isTrue);
      retry.onNetworkAvailable();
      expect(scheduler.active, isEmpty);
      retry.onForeground();
      expect(scheduler.pending.last.delay, Duration.zero);
      expect(scheduler.active.length, 1);
      expect(scheduled.delay, const Duration(milliseconds: 800));
      retry.stopAll(MozeRetryHaltReason.manualDisconnect);
      expect(scheduler.active, isEmpty);
    });

    test('exhausted attempts stop without unbounded retry', () async {
      var calls = 0;
      Future<MozeConnectionResult> attempt() async {
        calls++;
        return MozeConnectionResult.transient;
      }

      await retry.request('mac-1', attempt);
      for (var i = 0; i < 5 && scheduler.pending.isNotEmpty; i++) {
        scheduler.fireAll();
        await Future<void>.delayed(Duration.zero);
      }
      expect(calls, retry.policy.maxAttempts);
      expect(retry.stateFor('mac-1').halted, MozeRetryHaltReason.exhausted);
      expect(scheduler.active, isEmpty);
    });
  });
}
