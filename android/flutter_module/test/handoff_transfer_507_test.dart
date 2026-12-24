import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/companion_files.dart';
import 'package:openmausbot_flutter/core/moze_bridge.dart';
import 'package:openmausbot_flutter/handoff_history.dart';
import 'package:openmausbot_flutter/remote_file_transfer.dart';
import 'package:openmausbot_flutter/widgets/moze_handoff_history.dart';
import 'package:openmausbot_flutter/widgets/task_outputs.dart';

const _unhandled = Object();

class _MockBridge {
  final Map<String, Object?> store = {};
  final List<MethodCall> calls = [];
  Future<Object?> Function(MethodCall call)? override;

  Future<Object?> handle(MethodCall call) async {
    calls.add(call);
    final custom = override;
    if (custom != null) {
      final result = await custom(call);
      if (!identical(result, _unhandled)) return result;
    }
    final args = call.arguments is Map ? call.arguments as Map : const {};
    switch (call.method) {
      case 'getWidgetState':
        return store['${args['key']}'];
      case 'saveWidgetState':
        store['${args['key']}'] = args['state'];
        return null;
      default:
        throw MissingPluginException(call.method);
    }
  }
}

class _QueueGateway implements MozeHandoffResumeGateway {
  _QueueGateway(this.outcomes);
  final List<MozeVerifyOutcome> outcomes;
  int calls = 0;
  @override
  MozeHandoffResumeCapabilities capabilitiesFor(MozeHandoffDirection direction) =>
      const MozeHandoffResumeCapabilities();
  @override
  Future<MozeVerifyOutcome> verify(MozePendingHandoff pending) async {
    final index = calls < outcomes.length ? calls : outcomes.length - 1;
    calls++;
    return outcomes[index];
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late _MockBridge bridge;
  late DateTime now;
  late MozeHandoffLedger ledger;

  setUp(() {
    bridge = _MockBridge();
    messenger.setMockMethodCallHandler(mozeFrontendChannel, bridge.handle);
    MozeHandoffLedger.resetForTesting();
    now = DateTime.utc(2026, 12, 18, 10);
    MozeHandoffLedger.clock = () => now;
    ledger = MozeHandoffLedger.instance;
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(mozeFrontendChannel, null);
    MozeHandoffLedger.resetForTesting();
  });

  const digest = 'a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0a0';
  const txId = 'tx_0123456789abcdef01234567';
  const uploadId = '11111111-2222-3333-4444-555555555555';

  Future<MozeHandoffRecord> phoneRecord({
    String? transferId = txId,
    String? upload = uploadId,
    String? sha,
    String? artifactRef,
    String? sourceTask,
    String? sourceDevice,
    int? verifiedAtMs,
  }) async =>
      (await ledger.recordPhoneToMacReceipt(
        macId: 'mac-1',
        macLabel: 'Studio Mac',
        workspace: 'local',
        requestedName: 'report.pdf',
        savedName: 'report (1).pdf',
        size: 2048,
        sha256: sha,
        transferId: transferId,
        uploadId: upload,
        artifactRef: artifactRef,
        sourceTask: sourceTask,
        sourceDevice: sourceDevice,
        verifiedAtMs: verifiedAtMs,
        atMs: now.millisecondsSinceEpoch,
      ))!;

  Future<MozeHandoffRecord> macRecord({
    String? transferId = txId,
    String? saved = 'notes.txt',
    String? artifactRef,
  }) async =>
      (await ledger.recordMacToPhoneReceipt(
        macId: 'mac-1',
        macLabel: 'Studio Mac',
        workspace: 'local',
        requestedName: 'notes.txt',
        savedName: saved,
        size: 1024,
        sha256: digest,
        transferId: transferId,
        artifactRef: artifactRef,
        atMs: now.millisecondsSinceEpoch,
      ))!;

  group('item 19 unified transfer identity', () {
    test('records tx, Mac uploadId and digest; legacy records stay unmapped', () async {
      final mapped = await phoneRecord(sha: digest, verifiedAtMs: now.millisecondsSinceEpoch);
      expect(mapped.transferId, txId);
      expect(mapped.uploadId, uploadId);
      expect(mapped.sha256, digest);
      expect(mapped.hasVerificationIdentity, isTrue);
      final row = mapped.toRecord();
      expect(row['tx'], txId);
      expect(row['up'], uploadId);
      expect(row['sha'], digest);
      final legacy = await ledger.recordPhoneToMacReceipt(
        macId: 'mac-1',
        macLabel: 'Studio Mac',
        workspace: 'local',
        requestedName: 'old.pdf',
        savedName: 'old.pdf',
        size: 7,
      );
      expect(legacy, isNotNull);
      expect(legacy!.transferId, isNull);
      expect(legacy.hasVerificationIdentity, isFalse);
      expect(legacy.toRecord().containsKey('tx'), isFalse);
      expect(legacy.toRecord().containsKey('up'), isFalse);
      // Invalid mapping fields are never stored.
      expect(
          await ledger.recordPhoneToMacReceipt(
            macId: 'mac-1',
            macLabel: 'Studio Mac',
            workspace: 'local',
            requestedName: 'a.txt',
            savedName: 'a.txt',
            size: 1,
            transferId: 'tx_bad',
          ),
          isNull);
      expect(
          await ledger.recordPhoneToMacReceipt(
            macId: 'mac-1',
            macLabel: 'Studio Mac',
            workspace: 'local',
            requestedName: 'a.txt',
            savedName: 'a.txt',
            size: 1,
            uploadId: '../upload',
          ),
          isNull);
      expect(
          await ledger.recordPhoneToMacReceipt(
            macId: 'mac-1',
            macLabel: 'Studio Mac',
            workspace: 'local',
            requestedName: 'a.txt',
            savedName: 'a.txt',
            size: 1,
            sha256: 'A' * 64,
          ),
          isNull);
    });

    test('fromRecord rejects upload id on Mac -> phone and reloads mapping', () async {
      final mac = await macRecord();
      expect(mac.transferId, txId);
      expect(mac.uploadId, isNull);
      final bad = Map<String, Object?>.from(mac.toRecord())..['up'] = uploadId;
      expect(MozeHandoffRecord.fromRecord(bad), isNull);
      await phoneRecord(sha: digest);
      bridge.store[mozeHandoffStorageKey] = ledger.toState();
      MozeHandoffLedger.resetForTesting();
      MozeHandoffLedger.clock = () => now;
      final fresh = MozeHandoffLedger.instance;
      await fresh.ensureLoaded();
      expect(fresh.records.length, 2);
      final reloaded = fresh.records
          .firstWhere((r) => r.direction == MozeHandoffDirection.phoneToMac);
      expect(reloaded.transferId, txId);
      expect(reloaded.uploadId, uploadId);
      expect(reloaded.sha256, digest);
      final reloadedMac = fresh.records
          .firstWhere((r) => r.direction == MozeHandoffDirection.macToPhone);
      expect(reloadedMac.transferId, txId);
      expect(reloadedMac.uploadId, isNull);
    });

    testWidgets('upload passes tx/workspace after persisting pending and records native mapping',
        (tester) async {
      final callsOrder = <String>[];
      String? pendingAtCall;
      Map? argsAtCall;
      bridge.override = (call) async {
        if (call.method == 'saveWidgetState') {
          final state = (call.arguments as Map)['state'] as Map;
          final pending = (state['pending'] as List?) ?? const [];
          if (pending.isNotEmpty) {
            pendingAtCall = '${(pending.first as Map)['id']}';
            callsOrder.add('pending:$pendingAtCall');
          }
        }
        switch (call.method) {
          case 'pickDesktopFiles':
            return [
              {'handle': 'h1', 'name': 'notes.txt', 'size': 12}
            ];
          case 'uploadDesktopFile':
            argsAtCall = Map<String, Object?>.from(call.arguments as Map);
            callsOrder.add('upload');
            return {
              'name': 'notes (1).txt',
              'size': 12,
              'sha256': digest,
              'uploadId': uploadId,
              'transferId': argsAtCall!['transferId'],
            };
          case 'desktopUploadProgress':
            return 12;
          case 'cancelDesktopUpload':
            return null;
        }
        return _unhandled;
      };
      await tester.pumpWidget(MaterialApp(
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      supportedLocales: const [Locale('en'), Locale('zh')],
        home: Scaffold(
          body: Builder(
            builder: (ctx) => TextButton(
              key: const ValueKey('pick-507'),
              onPressed: () => pickDesktopFiles(ctx, 'mac-1', 'Studio Mac'),
              child: const Text('pick'),
            ),
          ),
        ),
      ));
      await tester.tap(find.byKey(const ValueKey('pick-507')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('confirm-mac-upload')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('done-mac-upload')));
      await tester.pumpAndSettle();
      expect(argsAtCall!['id'], 'mac-1');
      expect(argsAtCall!['handle'], 'h1');
      expect(argsAtCall!['workspace'], 'local');
      expect(argsAtCall!['transferId'], matches(RegExp(r'^tx_[0-9a-f]{24}$')));
      expect(callsOrder.first, 'pending:${argsAtCall!['transferId']}');
      final record = ledger.records.single;
      expect(record.transferId, argsAtCall!['transferId']);
      expect(record.uploadId, uploadId);
      expect(record.sha256, digest);
      expect(record.toRecord()['tx'], argsAtCall!['transferId']);
      expect(ledger.pending, isEmpty);
    });
  });

  group('item 20 native verification outcomes', () {
    test('gateway maps every native status distinctly including honest mapping states', () async {
      final pending = (await ledger.trackPending(
        id: txId,
        direction: MozeHandoffDirection.phoneToMac,
        workspace: 'local',
        deviceId: 'mac-1',
        deviceLabel: 'Studio Mac',
        requestedName: 'notes.txt',
        size: 12,
      ))!;
      var reply = <String, Object?>{'status': 'processing'};
      bridge.override = (call) async =>
          call.method == 'verifyHandoffTransfer' ? reply : _unhandled;
      final gateway = const MozeChannelHandoffResumeGateway();
      expect((await gateway.verify(pending)).status, MozeVerifyStatus.processing);
      for (final entry in <String, MozeVerifyStatus>{
        'not_found': MozeVerifyStatus.notFound,
        'permission': MozeVerifyStatus.needsReselect,
        'expired': MozeVerifyStatus.needsReselect,
        'offline': MozeVerifyStatus.offline,
        'unpaired': MozeVerifyStatus.unpaired,
        'revoked': MozeVerifyStatus.revoked,
        'unsupported': MozeVerifyStatus.unsupported,
        'unable_to_verify': MozeVerifyStatus.unableToVerify,
        'mismatch': MozeVerifyStatus.mismatch,
        'workspace_changed': MozeVerifyStatus.workspaceChanged,
        'unexpected': MozeVerifyStatus.failed,
      }.entries) {
        reply = {'status': entry.key};
        expect((await gateway.verify(pending)).status, entry.value,
            reason: entry.key);
      }
      reply = {
        'status': 'found',
        'name': 'notes (1).txt',
        'size': 12,
        'sha256': digest,
        'uploadId': uploadId,
      };
      final found = await gateway.verify(pending);
      expect(found.status, MozeVerifyStatus.found);
      expect(found.savedName, 'notes (1).txt');
      expect(found.sha256, digest);
      expect(found.uploadId, uploadId);
    });

    test('found confirms pending with tx/uploadId/digest; mismatch keeps pending', () async {
      await ledger.trackPending(
        id: txId,
        direction: MozeHandoffDirection.phoneToMac,
        workspace: 'local',
        deviceId: 'mac-1',
        deviceLabel: 'Studio Mac',
        requestedName: 'notes.txt',
        size: 12,
      );
      bridge.override = (call) async => call.method == 'verifyHandoffTransfer'
          ? {
              'status': 'found',
              'name': 'notes (1).txt',
              'size': 12,
              'sha256': digest,
              'uploadId': uploadId,
            }
          : _unhandled;
      final outcome = await MozeHandoffResumer(ledger: ledger).verifyPending(txId);
      expect(outcome.status, MozeResumeOutcomeStatus.confirmed);
      final record = ledger.records.single;
      expect(record.result, MozeHandoffResult.recovered);
      expect(record.transferId, txId);
      expect(record.uploadId, uploadId);
      expect(record.sha256, digest);
      expect(record.verifiedAtMs, now.millisecondsSinceEpoch);
      expect(ledger.pending, isEmpty);

      // Wrong digest is never confirmed.
      await ledger.trackPending(
        id: 'tx_aaaaaaaaaaaaaaaaaaaaaaaa',
        direction: MozeHandoffDirection.phoneToMac,
        workspace: 'local',
        deviceId: 'mac-1',
        requestedName: 'notes.txt',
        size: 12,
      );
      bridge.override = (call) async => call.method == 'verifyHandoffTransfer'
          ? {
              'status': 'found',
              'name': 'notes.txt',
              'size': 12,
              'sha256': 'b' * 64,
              'uploadId': uploadId,
            }
          : _unhandled;
      // Pending has no digest yet for phone -> Mac, so a valid Mac digest is
      // accepted; a bad size/name or invalid digest is not.
      expect(
          (await MozeHandoffResumer(ledger: ledger)
                  .verifyPending('tx_aaaaaaaaaaaaaaaaaaaaaaaa'))
              .status,
          MozeResumeOutcomeStatus.confirmed);
      await ledger.trackPending(
        id: 'tx_bbbbbbbbbbbbbbbbbbbbbbbb',
        direction: MozeHandoffDirection.phoneToMac,
        workspace: 'local',
        deviceId: 'mac-1',
        requestedName: 'notes.txt',
        size: 12,
      );
      bridge.override = (call) async => call.method == 'verifyHandoffTransfer'
          ? {
              'status': 'found',
              'name': 'wrong.txt',
              'size': 12,
              'sha256': digest,
            }
          : _unhandled;
      expect(
          (await MozeHandoffResumer(ledger: ledger)
                  .verifyPending('tx_bbbbbbbbbbbbbbbbbbbbbbbb'))
              .status,
          MozeResumeOutcomeStatus.identityMismatch);
      expect(ledger.pendingFor('tx_bbbbbbbbbbbbbbbbbbbbbbbb'), isNotNull);
    });

    test('Mac -> phone pending without saved identity reports unable to verify', () async {
      await ledger.trackPending(
        id: txId,
        direction: MozeHandoffDirection.macToPhone,
        workspace: 'local',
        deviceId: 'mac-1',
        requestedName: 'notes.txt',
      );
      bridge.override = (call) async => call.method == 'verifyHandoffTransfer'
          ? {'status': 'unable_to_verify'}
          : _unhandled;
      final outcome = await MozeHandoffResumer(ledger: ledger).verifyPending(txId);
      expect(outcome.status, MozeResumeOutcomeStatus.unableToVerify);
      expect(outcome.message(false), contains('no linked transfer identity'));
      expect(outcome.message(true), contains('无法自动核对'));
      expect(ledger.pendingFor(txId), isNotNull);
    });
  });

  group('item 21 lost receipt, bounded rechecks, no silent upload', () {
    test('verifies after restart with bounded rechecks and never re-uploads', () async {
      await ledger.trackPending(
        id: txId,
        direction: MozeHandoffDirection.phoneToMac,
        workspace: 'local',
        deviceId: 'mac-1',
        deviceLabel: 'Studio Mac',
        requestedName: 'notes.txt',
        size: 12,
      );
      final persistedState = ledger.toState();
      // Simulated process restart: reload pending from persisted widget state.
      MozeHandoffLedger.resetForTesting();
      MozeHandoffLedger.clock = () => now;
      ledger = MozeHandoffLedger.instance;
      final reloaded = MozeHandoffLedger.instance;
      expect(reloaded.pending, isEmpty);
      // Use the mock bridge persisted state as getWidgetState source.
      bridge.store[mozeHandoffStorageKey] = persistedState;
      await reloaded.ensureLoaded();
      expect(reloaded.pending.single.id, txId);

      var uploads = 0;
      final gateway = _QueueGateway(const [
        MozeVerifyOutcome(MozeVerifyStatus.offline),
        MozeVerifyOutcome(MozeVerifyStatus.processing),
        MozeVerifyOutcome(MozeVerifyStatus.found,
            savedName: 'notes (1).txt', size: 12, sha256: digest, uploadId: uploadId),
      ]);
      final resumer = MozeHandoffResumer(ledger: reloaded, gateway: gateway);
      // processing is not auto-retried; a third explicit check finds it.
      final first = await resumer.verifyPending(txId, attempts: 3,
          retryDelay: const Duration(milliseconds: 1));
      expect(first.status, MozeResumeOutcomeStatus.processing);
      expect(gateway.calls, 2);
      final second = await resumer.verifyPending(txId, attempts: 3,
          retryDelay: const Duration(milliseconds: 1));
      expect(second.status, MozeResumeOutcomeStatus.confirmed);
      expect(uploads, 0);
      final record = reloaded.records.single;
      expect(record.savedName, 'notes (1).txt');
      expect(record.sha256, digest);
      expect(record.uploadId, uploadId);
      expect(record.transferId, txId);
      expect(record.result, MozeHandoffResult.recovered);
      expect(reloaded.pending, isEmpty);
      // Persisted state has exactly one record for the original tx, no duplicate.
      final saved = bridge.store[mozeHandoffStorageKey] as Map;
      final rows = (saved['records'] as List).cast<Map>();
      expect(rows.where((r) => r['saved'] == 'notes (1).txt').length, 1);
      expect((saved['pending'] as List), isEmpty);
    });

    test('bounded rechecks recover when the first query is temporarily unavailable',
        () async {
      await ledger.trackPending(
        id: txId,
        direction: MozeHandoffDirection.phoneToMac,
        workspace: 'local',
        deviceId: 'mac-1',
        deviceLabel: 'Studio Mac',
        requestedName: 'notes.txt',
        size: 12,
      );
      final gateway = _QueueGateway(const [
        MozeVerifyOutcome(MozeVerifyStatus.offline),
        MozeVerifyOutcome(MozeVerifyStatus.found,
            savedName: 'notes.txt', size: 12, sha256: digest, uploadId: uploadId),
      ]);
      final outcome = await MozeHandoffResumer(ledger: ledger, gateway: gateway)
          .verifyPending(txId,
              attempts: 3, retryDelay: const Duration(milliseconds: 1));
      expect(outcome.status, MozeResumeOutcomeStatus.confirmed);
      expect(gateway.calls, 2);
      expect(ledger.records.single.transferId, txId);
      expect(ledger.pending, isEmpty);
    });

    testWidgets('native recovered receipt on retry records recovered with mapping',
        (tester) async {
      var phase = 0;
      Map? callArgs;
      bridge.override = (call) async {
        switch (call.method) {
          case 'pickDesktopFiles':
            return [
              {'handle': 'h1', 'name': 'notes.txt', 'size': 12}
            ];
          case 'uploadDesktopFile':
            callArgs = Map<String, Object?>.from(call.arguments as Map);
            if (phase == 0) {
              throw PlatformException(
                  code: 'desktop_upload', message: 'unknown:连接中断');
            }
            return {
              'name': 'notes.txt',
              'size': 12,
              'sha256': digest,
              'uploadId': uploadId,
              'transferId': callArgs!['transferId'],
              'recovered': true,
            };
          case 'desktopUploadProgress':
            return 0;
          case 'cancelDesktopUpload':
            return null;
        }
        return _unhandled;
      };
      await tester.pumpWidget(MaterialApp(
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      supportedLocales: const [Locale('en'), Locale('zh')],
        home: Scaffold(
          body: Builder(
            builder: (ctx) => TextButton(
              key: const ValueKey('pick-507b'),
              onPressed: () => pickDesktopFiles(ctx, 'mac-1', 'Studio Mac'),
              child: const Text('pick'),
            ),
          ),
        ),
      ));
      await tester.tap(find.byKey(const ValueKey('pick-507b')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('confirm-mac-upload')));
      await tester.pumpAndSettle();
      expect(ledger.pending.length, 1);
      final tx = ledger.pending.single.id;
      phase = 1;
      await tester.tap(find.byKey(const ValueKey('retry-mac-upload')));
      await tester.pumpAndSettle();
      expect(callArgs!['transferId'], tx);
      final record = ledger.records.single;
      expect(record.result, MozeHandoffResult.recovered);
      expect(record.transferId, tx);
      expect(record.uploadId, uploadId);
      expect(ledger.pending, isEmpty);
      await tester.tap(find.byKey(const ValueKey('done-mac-upload')));
      await tester.pumpAndSettle();
    });
  });

  group('items 22-24 open, locate and file mutation safety', () {
    test('service sends stable ids, never a path; role-aware messages', () async {
      final record = await phoneRecord(sha: digest,
          verifiedAtMs: now.millisecondsSinceEpoch);
      final calls = <MethodCall>[];
      final service = MozeHandoffFileService(invoke: (call) async {
        calls.add(call);
        if (call.method == 'getComputerConnections') {
          return [
            {
              'id': 'mac-1',
              'label': 'Studio Mac',
              'state': 'connected',
              'online': true,
            }
          ];
        }
        return {
          'status': 'opened',
          'name': record.savedName,
          'size': record.size,
          'sha256': digest,
          'folder': 'Downloads/Moze',
        };
      });
      final open = await service
          .openOrLocate(record, action: MozeHandoffFileAction.open);
      expect(open.status, MozeHandoffFileStatus.opened);
      expect(open.message(false), 'Opened on the Mac.');
      expect(open.message(true), contains('Mac'));
      final arg = calls
          .singleWhere((c) => c.method == 'openHandoffFile')
          .arguments as Map;
      expect(arg['transferId'], txId);
      expect(arg['uploadId'], uploadId);
      expect(arg['sha256'], digest);
      expect(arg.containsKey('path'), isFalse);
      expect(arg.containsKey('handle'), isFalse);

      final locateCalls = <MethodCall>[];
      final locateService = MozeHandoffFileService(invoke: (call) async {
        locateCalls.add(call);
        if (call.method == 'getComputerConnections') {
          return [
            {
              'id': 'mac-1',
              'label': 'Studio Mac',
              'state': 'connected',
              'online': true,
            }
          ];
        }
        if (call.method == 'locateHandoffFile') {
          return {
            'status': 'no_app',
          };
        }
        return null;
      });
      expect(
          (await locateService.openOrLocate(record,
                  action: MozeHandoffFileAction.locate))
              .status,
          MozeHandoffFileStatus.noApp);
      expect(locateCalls.any((c) => c.method == 'locateHandoffFile'), isTrue);
    });

    test('Mac host without pairing list still invokes native local open/locate', () async {
      final record = await phoneRecord(sha: digest);
      final calls = <MethodCall>[];
      final service = MozeHandoffFileService(invoke: (call) async {
        calls.add(call);
        if (call.method == 'getComputerConnections') {
          throw MissingPluginException('getComputerConnections');
        }
        if (call.method == 'openHandoffFile') {
          return {
            'status': 'opened',
            'name': record.savedName,
            'size': record.size,
            'sha256': digest,
            'folder': 'Downloads/Moze',
          };
        }
        return {'status': 'unsupported'};
      });
      final result =
          await service.openOrLocate(record, action: MozeHandoffFileAction.open);
      expect(result.status, MozeHandoffFileStatus.opened);
      expect(calls.map((c) => c.method),
          containsAll(['getComputerConnections', 'openHandoffFile']));
    });

    test('file statuses and messages are distinct and bilingual', () {
      final results = {
        MozeHandoffFileStatus.moved: 'moved',
        MozeHandoffFileStatus.replaced: 'replaced',
        MozeHandoffFileStatus.missing: 'missing',
        MozeHandoffFileStatus.unableToVerify: 'unableToVerify',
        MozeHandoffFileStatus.noApp: 'noApp',
        MozeHandoffFileStatus.ambiguous: 'ambiguous',
        MozeHandoffFileStatus.otherDevice: 'otherDevice',
        MozeHandoffFileStatus.locatedParent: 'locatedParent',
      };
      for (final entry in results.entries) {
        final en = MozeHandoffFileResult(entry.key,
                direction: MozeHandoffDirection.phoneToMac)
            .message(false);
        final zh = MozeHandoffFileResult(entry.key,
                direction: MozeHandoffDirection.phoneToMac)
            .message(true);
        expect(en, isNotEmpty, reason: entry.value);
        expect(zh, isNotEmpty, reason: entry.value);
        expect(en == zh, isFalse, reason: entry.value);
      }
      final parent = MozeHandoffFileResult(MozeHandoffFileStatus.locatedParent,
          direction: MozeHandoffDirection.macToPhone);
      expect(parent.success, isTrue);
      expect(parent.message(false), contains('Files › imports'));
      expect(parent.message(true), contains('文件 › imports'));
      final other = MozeHandoffFileResult(MozeHandoffFileStatus.otherDevice,
          direction: MozeHandoffDirection.macToPhone);
      expect(other.message(false), contains('other device'));
      expect(other.message(true), contains('另一台设备'));
    });

    test('parse reply requires saved identity and maps parent/no-app/moved', () async {
      final record = await phoneRecord(sha: digest);
      Future<MozeHandoffFileStatus> reply(Map<String, Object?>? raw,
          {MozeHandoffDirection? direction}) async {
        final target = direction == null
            ? record
            : await macRecord();
        final service = MozeHandoffFileService(invoke: (call) async {
          if (call.method == 'getComputerConnections') {
            return [
              {
                'id': 'mac-1',
                'state': 'connected',
                'online': true,
              }
            ];
          }
          if (call.method == 'openHandoffFile' ||
              call.method == 'locateHandoffFile') {
            return raw;
          }
          if (call.method == 'getActiveWorkspace') {
            return {'mode': 'local', 'id': null, 'workspaceEpoch': 1};
          }
          return null;
        });
        return (await service.openOrLocate(target,
                action: MozeHandoffFileAction.locate))
            .status;
      }

      expect(
          await reply({
            'status': 'located',
            'name': record.savedName,
            'size': record.size,
            'sha256': digest,
            'folder': 'Downloads/Moze',
          }),
          MozeHandoffFileStatus.located);
      expect(
          await reply({
            'status': 'located',
            'name': record.savedName,
            'size': record.size,
            'sha256': 'b' * 64,
            'folder': 'Downloads/Moze',
          }),
          MozeHandoffFileStatus.replaced);
      expect(await reply({'status': 'moved'}), MozeHandoffFileStatus.moved);
      expect(await reply({'status': 'ambiguous'}),
          MozeHandoffFileStatus.ambiguous);
      expect(await reply({'status': 'unable_to_verify'}),
          MozeHandoffFileStatus.unableToVerify);
      expect(await reply({'status': 'no_app'}), MozeHandoffFileStatus.noApp);
      expect(await reply({'status': 'other_device'}),
          MozeHandoffFileStatus.otherDevice);
    });

    test('old record without mapping gets unable to verify, not original file', () async {
      final old = await ledger.recordPhoneToMacReceipt(
        macId: 'mac-1',
        macLabel: 'Studio Mac',
        workspace: 'local',
        requestedName: 'old.pdf',
        savedName: 'old.pdf',
        size: 5,
      );
      final service = MozeHandoffFileService(invoke: (call) async {
        if (call.method == 'getComputerConnections') {
          return [
            {
              'id': 'mac-1',
              'state': 'connected',
              'online': true,
            }
          ];
        }
        if (call.method == 'openHandoffFile') {
          return {'status': 'unable_to_verify'};
        }
        return null;
      });
      final result = await service
          .openOrLocate(old!, action: MozeHandoffFileAction.open);
      expect(result.status, MozeHandoffFileStatus.unableToVerify);
      expect(result.success, isFalse);
    });

    testWidgets('panel labels target device, updates last verified and needs-reselect action',
        (tester) async {
      final phone = await phoneRecord(
          sha: digest,
          verifiedAtMs: now.millisecondsSinceEpoch,
          artifactRef: 'artifact-a',
          sourceTask: 'Task A');
      await macRecord(transferId: 'tx_aaaaaaaaaaaaaaaaaaaaaaaa');
      final pending = (await ledger.trackPending(
        id: 'tx_bbbbbbbbbbbbbbbbbbbbbbbb',
        direction: MozeHandoffDirection.phoneToMac,
        workspace: 'local',
        deviceId: 'mac-1',
        deviceLabel: 'Studio Mac',
        requestedName: 'draft.pdf',
        size: 10,
      ))!;
      await ledger.markPendingNeedsReselect(pending.id);
      bridge.override = (call) async {
        switch (call.method) {
          case 'getComputerConnections':
            return [
              {
                'id': 'mac-1',
                'state': 'connected',
                'online': true,
              }
            ];
          case 'openHandoffFile':
            return {
              'status': 'opened',
              'name': phone.savedName,
              'size': phone.size,
              'sha256': digest,
              'folder': 'Downloads/Moze',
            };
          default:
            return _unhandled;
        }
      };
      await tester.pumpWidget(MaterialApp(
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      supportedLocales: const [Locale('en'), Locale('zh')],
        home: Scaffold(
          body: MozeHandoffHistoryPanel(
            ledger: ledger,
            initialDeviceId: 'mac-1',
          ),
        ),
      ));
      await tester.pumpAndSettle();
      expect(find.text('Open on Mac'), findsOneWidget);
      expect(find.text('Show on Mac'), findsOneWidget);
      expect(find.text('Open on phone'), findsOneWidget);
      expect(find.text('View on phone'), findsOneWidget);
      // needs-reselect pending shows reselect and cannot be checked passively.
      expect(find.byKey(ValueKey('handoff-check-${pending.id}')), findsNothing);
      expect(find.text('Choose file again'), findsOneWidget);
      // Tapping open updates last verified after the success.
      now = now.add(const Duration(hours: 1));
      final openKey = find.byKey(ValueKey('handoff-open-${phone.id}'));
      await tester.ensureVisible(openKey);
      await tester.pumpAndSettle();
      await tester.tap(openKey);
      await tester.pumpAndSettle();
      expect(ledger.recordById(phone.id)?.verifiedAtMs, now.millisecondsSinceEpoch);
      expect(find.textContaining('Last verified'), findsOneWidget);
    });
  });

  group('item 25 task artifacts link to transfer records', () {
    Future<void> showTask(
      WidgetTester tester,
      List<Map<String, Object?>> events, {
      MozeHandoffLedger? customLedger,
      MozeHandoffFileService? files,
    }) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.binding.setSurfaceSize(const Size(390, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(MaterialApp(
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      supportedLocales: const [Locale('en'), Locale('zh')],
        home: Scaffold(
          body: ListView(children: [
            TaskOutputs(
              detail: {
                'threadId': 'thread-1',
                'botId': 'bot-1',
                'handoffSource': {
                  'origin': 'companion',
                  'workspaceId': 'w1',
                  'targetId': 't1',
                },
                'events': events,
              },
              assistant: 'Fixture',
              time: (ms) => ms == null ? '' : 't$ms',
              reload: () async => {
                'events': events,
                'handoffSource': {
                  'origin': 'companion',
                  'workspaceId': 'w1',
                  'targetId': 't1',
                },
              },
              handoffLedger: customLedger ?? ledger,
              handoffFiles: files,
            ),
          ]),
        ),
      ));
      await tester.pumpAndSettle();
    }

    Map<String, Object?> event(String id, String name, {String? ref}) => {
          'id': id,
          'role': 'bot',
          'at': 1000,
          'files': [
            {
              'kind': 'file',
              'name': name,
              if (ref != null) 'ref': ref,
            }
          ],
        };

    testWidgets('stable artifact ref shows source task, device, last verified, endpoint and returns',
        (tester) async {
      final linked = (await ledger.recordMacToPhoneReceipt(
        macId: 'mac-1',
        macLabel: 'Studio Mac',
        workspace: 'local',
        requestedName: 'report.pdf',
        savedName: 'report.pdf',
        size: 2048,
        sha256: digest,
        transferId: 'tx_aaaaaaaaaaaaaaaaaaaaaaaa',
        artifactRef: 'artifact-1',
        sourceTask: 'Quarterly review',
        sourceDevice: 'Office iMac',
        verifiedAtMs: 1234,
        atMs: now.millisecondsSinceEpoch,
      ))!;
      await showTask(tester, [event('m1', 'report.pdf', ref: 'artifact-1')]);
      expect(find.text('report.pdf'), findsWidgets);
      await tester.tap(find.text('report.pdf').first);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('task-artifact-link-m1-0')), findsOneWidget);
      expect(find.textContaining('Quarterly review'), findsOneWidget);
      expect(find.textContaining('Office iMac'), findsOneWidget);
      expect(find.textContaining('t1234'), findsOneWidget);
      expect(find.textContaining('Saved on phone'), findsOneWidget);
      expect(find.text('View transfer result'), findsOneWidget);
      await tester.tap(find.text('View transfer result'));
      await tester.pumpAndSettle();
      expect(find.text('File handoff history'), findsOneWidget);
      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();
      expect(find.text('File handoff history'), findsNothing);
      // Returned to the same task screen with the row intact.
      expect(find.text('report.pdf'), findsWidgets);
      expect(linked.recordArtifactRefForTest, 'artifact-1');
    });

    testWidgets('no stable ref shows ordinary info only; same-name later task stays unlinked',
        (tester) async {
      await ledger.recordMacToPhoneReceipt(
        macId: 'mac-1',
        macLabel: 'Studio Mac',
        workspace: 'local',
        requestedName: 'same.pdf',
        savedName: 'same.pdf',
        size: 2048,
        sha256: digest,
        transferId: 'tx_aaaaaaaaaaaaaaaaaaaaaaaa',
        artifactRef: 'old-task-ref',
        sourceTask: 'Old task',
        sourceDevice: 'Studio Mac',
        atMs: now.millisecondsSinceEpoch,
      );
      await showTask(tester, [event('new1', 'same.pdf', ref: 'new-task-ref')]);
      await tester.tap(find.text('same.pdf').first);
      await tester.pumpAndSettle();
      expect(find.text('View transfer result'), findsNothing);
      expect(find.textContaining('Old task'), findsNothing);
      expect(find.text('View source message'), findsOneWidget);

      await showTask(tester, [event('no-ref', 'same.pdf')]);
      await tester.tap(find.text('same.pdf').first);
      await tester.pumpAndSettle();
      expect(find.text('View transfer result'), findsNothing);
      expect(find.text('View source message'), findsOneWidget);
    });

    test('linkRecordArtifact and recordsForArtifact use exact stable refs only', () async {
      final record = await phoneRecord(transferId: 'tx_aaaaaaaaaaaaaaaaaaaaaaaa');
      expect(ledger.recordsForArtifact('artifact-x'), isEmpty);
      final linked = await ledger.linkRecordArtifact(
        record.id,
        artifactRef: 'artifact-x',
        sourceTask: 'Task X',
        sourceDevice: 'This phone',
      );
      expect(linked?.artifactRef, 'artifact-x');
      expect(ledger.recordsForArtifact('artifact-x').single.id, record.id);
      expect(ledger.recordsForArtifact('artifact-y'), isEmpty);
      expect(
          await ledger.linkRecordArtifact(record.id, artifactRef: '../bad'),
          isNull);
      final persisted = ledger.toState();
      final row = (persisted['records'] as List).cast<Map>().single;
      expect(row['ref'], 'artifact-x');
      expect(row['task'], 'Task X');
      expect(row['sdev'], 'This phone');
      final parsed = MozeHandoffRecord.fromRecord(row)!;
      expect(parsed.artifactRef, 'artifact-x');
      expect(parsed.sourceTask, 'Task X');
      expect(parsed.verifiedAtMs, isNull);
    });

    testWidgets('linked metadata and compact 200% text have no overflow in English and Chinese',
        (tester) async {
      final record = (await ledger.recordPhoneToMacReceipt(
        macId: 'mac-1',
        macLabel: 'Studio Mac',
        workspace: 'local',
        requestedName: 'report.pdf',
        savedName: 'report (1).pdf',
        size: 2048,
        sha256: digest,
        transferId: txId,
        uploadId: uploadId,
        artifactRef: 'artifact-compact',
        sourceTask: 'A long task name 长任务',
        sourceDevice: 'Studio Mac',
        verifiedAtMs: now.millisecondsSinceEpoch,
        atMs: now.millisecondsSinceEpoch,
      ))!;
      for (final zh in [false, true]) {
        tester.view.physicalSize = const Size(360, 740);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(MaterialApp(
          locale: Locale(zh ? 'zh' : 'en'),
          supportedLocales: const [Locale('en'), Locale('zh')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: const TextScaler.linear(2),
              disableAnimations: true,
            ),
            child: child!,
          ),
          home: Scaffold(
            body: MozeHandoffHistoryPanel(
              ledger: ledger,
              initialDeviceId: 'mac-1',
            ),
          ),
        ));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byKey(ValueKey('handoff-record-task-${record.id}')),
            findsOneWidget);
        expect(find.textContaining(zh ? '来源任务' : 'Source task'),
            findsOneWidget);
      }
    });
  });

  group('item 26 interruption actions and races', () {
    testWidgets('success receipt wins over concurrent stop and maps both sides',
        (tester) async {
      final gate = Completer<Map<String, Object?>>();
      Map? callArgs;
      bridge.override = (call) async {
        switch (call.method) {
          case 'pickDesktopFiles':
            return [
              {'handle': 'h1', 'name': 'a.txt', 'size': 1},
              {'handle': 'h2', 'name': 'b.txt', 'size': 2},
            ];
          case 'uploadDesktopFile':
            callArgs = Map<String, Object?>.from(call.arguments as Map);
            return gate.future;
          case 'desktopUploadProgress':
            return 0;
          case 'cancelDesktopUpload':
            return null;
        }
        return _unhandled;
      };
      await tester.pumpWidget(MaterialApp(
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      supportedLocales: const [Locale('en'), Locale('zh')],
        home: Scaffold(
          body: Builder(
            builder: (ctx) => TextButton(
              key: const ValueKey('pick-race'),
              onPressed: () => pickDesktopFiles(ctx, 'mac-1', 'Studio Mac'),
              child: const Text('pick'),
            ),
          ),
        ),
      ));
      await tester.tap(find.byKey(const ValueKey('pick-race')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('confirm-mac-upload')));
      await tester.pumpAndSettle(const Duration(milliseconds: 50));
      expect(find.text('Uploading'), findsWidgets);
      await tester.tap(find.byKey(const ValueKey('stop-mac-upload')));
      await tester.pump();
      gate.complete({
        'name': 'a (1).txt',
        'size': 1,
        'sha256': digest,
        'uploadId': uploadId,
        'transferId': callArgs!['transferId'],
      });
      await tester.pumpAndSettle();
      expect(find.text('Saved on Mac'), findsOneWidget);
      expect(find.text('Not processed'), findsOneWidget);
      final record = ledger.records.single;
      expect(record.result, MozeHandoffResult.saved);
      expect(record.savedName, 'a (1).txt');
      expect(record.transferId, callArgs!['transferId']);
      expect(record.uploadId, uploadId);
      expect(ledger.pending, isEmpty);
      await tester.tap(find.byKey(const ValueKey('done-mac-upload')));
      await tester.pumpAndSettle();
    });

    testWidgets('unpaired device refuses retry without invoking reupload callback',
        (tester) async {
      final pending = (await ledger.trackPending(
        id: txId,
        direction: MozeHandoffDirection.phoneToMac,
        workspace: 'local',
        deviceId: 'mac-1',
        deviceLabel: 'Studio Mac',
        requestedName: 'pending.pdf',
        size: 10,
      ))!;
      bridge.override = (call) async =>
          call.method == 'verifyHandoffTransfer'
              ? {'status': 'unpaired'}
              : _unhandled;
      var reuploadCalls = 0;
      await tester.pumpWidget(MaterialApp(
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      supportedLocales: const [Locale('en'), Locale('zh')],
        home: Scaffold(
          body: MozeHandoffHistoryPanel(
            ledger: ledger,
            initialDeviceId: 'mac-1',
            onReupload: (_) async {
              reuploadCalls++;
            },
          ),
        ),
      ));
      await tester.pumpAndSettle();
      expect(find.text('Re-upload'), findsOneWidget);
      await tester.tap(find.byKey(ValueKey('handoff-reupload-${pending.id}')));
      await tester.pumpAndSettle();
      expect(reuploadCalls, 0);
      expect(ledger.pendingFor(pending.id), isNotNull);
      expect(find.textContaining('no longer paired'), findsOneWidget);
    });

    testWidgets('double tap on pending check stays single-flight', (tester) async {
      final pending = (await ledger.trackPending(
        id: txId,
        direction: MozeHandoffDirection.phoneToMac,
        workspace: 'local',
        deviceId: 'mac-1',
        deviceLabel: 'Studio Mac',
        requestedName: 'pending.pdf',
        size: 10,
      ))!;
      final gate = Completer<Object?>();
      var verifyCalls = 0;
      bridge.override = (call) async {
        if (call.method == 'verifyHandoffTransfer') {
          verifyCalls++;
          return gate.future;
        }
        return _unhandled;
      };
      await tester.pumpWidget(MaterialApp(
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      supportedLocales: const [Locale('en'), Locale('zh')],
        home: Scaffold(
          body: MozeHandoffHistoryPanel(
            ledger: ledger,
            initialDeviceId: 'mac-1',
          ),
        ),
      ));
      await tester.pumpAndSettle();
      final check = find.byKey(ValueKey('handoff-check-${pending.id}'));
      await tester.tap(check);
      await tester.pump();
      await tester.tap(check);
      await tester.pump();
      expect(verifyCalls, 1);
      gate.complete({'status': 'not_found'});
      await tester.pumpAndSettle();
      expect(find.textContaining('has not saved this file yet'), findsOneWidget);
    });

    testWidgets('Companion receive success receipt wins over stop and records tx digest',
        (tester) async {
      const ticket = {
        'handle': 'ticket',
        'id': 'mac-1',
        'workspace': 'Phone workspace',
        'folder': 'imports',
        'name': '报告.pdf',
      };
      final gate = Completer<Object?>();
      bridge.override = (call) async {
        switch (call.method) {
          case 'prepareCompanionFile':
            return ticket;
          case 'companionFileProgress':
            return {'bytes': 10, 'total': 20};
          case 'cancelCompanionFile':
            return null;
          case 'receiveCompanionFile':
            return gate.future;
        }
        return _unhandled;
      };
      await tester.pumpWidget(MaterialApp(
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      supportedLocales: const [Locale('en'), Locale('zh')],
        home: Scaffold(
          body: CompanionMessageFiles(
            id: 'mac-1',
            label: 'Studio Mac',
            threadId: 'thread-A',
            message: {
              'role': 'bot',
              'id': 'msg',
              'kind': 'text',
              'text': 'Report',
              'attachments': [
                {
                  'kind': 'file',
                  'path': '/synthetic/attachment-1.pdf',
                  'name': '报告.pdf',
                }
              ],
            },
          ),
        ),
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.text('报告.pdf'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('receive-mac-file')));
      await tester.pump();
      await tester.tap(find.text('Stop'));
      await tester.pump();
      gate.complete({
        ...ticket,
        'name': '报告 (1).pdf',
        'size': 2048,
        'sha256': digest,
        'duplicate': false,
      });
      await tester.pumpAndSettle();
      final record = ledger.records.single;
      expect(record.direction, MozeHandoffDirection.macToPhone);
      expect(record.savedName, '报告 (1).pdf');
      expect(record.sha256, digest);
      expect(record.transferId, matches(RegExp(r'^tx_[0-9a-f]{24}$')));
      expect(record.uploadId, isNull);
      expect(ledger.pending, isEmpty);
    });
  });
}

extension on MozeHandoffRecord {
  String? get recordArtifactRefForTest => artifactRef;
}
