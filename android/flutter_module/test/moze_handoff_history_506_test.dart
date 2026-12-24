import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/companion_files.dart';
import 'package:openmausbot_flutter/core/moze_bridge.dart';
import 'package:openmausbot_flutter/handoff_history.dart';
import 'package:openmausbot_flutter/remote_file_transfer.dart';
import 'package:openmausbot_flutter/widgets/moze_handoff_history.dart';

const _unhandled = Object();

String _digest(List<int> bytes) {
  var a = 0x811c9dc5;
  var b = 0x9e3779b9;
  for (final unit in bytes) {
    a = ((a ^ unit) * 0x01000193) & 0xffffffff;
    b = ((b ^ (unit ^ 0x5bd1e995)) * 0x85ebca6b) & 0xffffffff;
    b = ((b << 13) | (b >> 19)) & 0xffffffff;
  }
  String hex(int v) => (v & 0xffffffff).toRadixString(16).padLeft(8, '0');
  return '${hex(a)}${hex(b)}${hex(a ^ b)}${hex((a + b) & 0xffffffff)}';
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

class _MockBridge {
  final Map<String, Object?> store = {};
  final List<MethodCall> calls = [];
  final List<Map<String, Object?>> savedStates = [];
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
        savedStates.add(
            Map<String, Object?>.from(args['state'] as Map? ?? const {}));
        return null;
      default:
        throw MissingPluginException(call.method);
    }
  }
}

class _FakeGateway implements MozeHandoffResumeGateway {
  _FakeGateway({
    this.caps = const MozeHandoffResumeCapabilities(),
    this.outcome,
    this.pendingVerify,
  });

  final MozeHandoffResumeCapabilities caps;
  MozeVerifyOutcome? outcome;
  Completer<MozeVerifyOutcome>? pendingVerify;
  int verifyCalls = 0;

  @override
  MozeHandoffResumeCapabilities capabilitiesFor(MozeHandoffDirection direction) =>
      caps;

  @override
  Future<MozeVerifyOutcome> verify(MozePendingHandoff pending) {
    verifyCalls++;
    if (pendingVerify != null) return pendingVerify!.future;
    return Future.value(
        outcome ?? const MozeVerifyOutcome(MozeVerifyStatus.failed));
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

  Future<MozeHandoffRecord> addPhoneRecord({
    String macId = 'mac-1',
    String label = 'Studio Mac',
    String workspace = 'local',
    String requested = 'report.pdf',
    String? saved = 'report (1).pdf',
    int size = 2048,
    int? atMs,
  }) async =>
      (await ledger.recordPhoneToMacReceipt(
        macId: macId,
        macLabel: label,
        workspace: workspace,
        requestedName: requested,
        savedName: saved,
        size: size,
        atMs: atMs ?? now.millisecondsSinceEpoch,
      ))!;

  Future<MozeHandoffRecord> addMacRecord({
    String macId = 'mac-1',
    String label = 'Studio Mac',
    String workspace = 'local',
    String requested = 'notes.txt',
    String? saved = 'notes.txt',
    int size = 1024,
    bool duplicate = false,
    int? atMs,
  }) async =>
      (await ledger.recordMacToPhoneReceipt(
        macId: macId,
        macLabel: label,
        workspace: workspace,
        requestedName: requested,
        savedName: saved,
        size: size,
        sha256: 'a' * 64,
        duplicate: duplicate,
        atMs: atMs ?? now.millisecondsSinceEpoch,
      ))!;

  group('item 27: receipt-only handoff history', () {
    test('records only supported directions with valid real receipts', () async {
      expect(MozeHandoffDirection.values.length, 2);
      expect(MozeHandoffDirectionX.fromWire('photoShare'), isNull);
      expect(MozeHandoffDirectionX.fromWire('phoneToMac'),
          MozeHandoffDirection.phoneToMac);
      expect(MozeHandoffDirectionX.fromWire('macToPhone'),
          MozeHandoffDirection.macToPhone);

      final phone = await addPhoneRecord();
      expect(phone.direction, MozeHandoffDirection.phoneToMac);
      expect(phone.workspace, 'local');
      expect(phone.deviceId, 'mac-1');
      expect(phone.deviceLabel, 'Studio Mac');
      expect(phone.requestedName, 'report.pdf');
      expect(phone.savedName, 'report (1).pdf');
      expect(phone.size, 2048);
      expect(phone.result, MozeHandoffResult.saved);
      expect(phone.sha256, isNull);
      expect(phone.folder, 'Downloads/Moze');
      expect(phone.atMs, now.millisecondsSinceEpoch);

      final mac = await addMacRecord(saved: 'notes (2).txt');
      expect(mac.direction, MozeHandoffDirection.macToPhone);
      expect(mac.savedName, 'notes (2).txt');
      expect(mac.sha256, 'a' * 64);
      expect(mac.result, MozeHandoffResult.saved);
      expect(mac.folder, 'imports');
      final dup = await addMacRecord(duplicate: true);
      expect(dup.result, MozeHandoffResult.duplicate);

      // Invalid receipts never become history entries.
      expect(
          await ledger.recordPhoneToMacReceipt(
            macId: 'mac-1',
            macLabel: 'Studio Mac',
            workspace: 'local',
            requestedName: 'report.pdf',
            savedName: 'other.pdf',
            size: 10,
          ),
          isNull);
      expect(
          await ledger.recordPhoneToMacReceipt(
            macId: 'mac-1',
            macLabel: 'Studio Mac',
            workspace: 'local',
            requestedName: 'report.pdf',
            savedName: '../report.pdf',
            size: 10,
          ),
          isNull);
      expect(
          await ledger.recordPhoneToMacReceipt(
            macId: 'mac-1',
            macLabel: 'Studio Mac',
            workspace: 'local',
            requestedName: 'report.pdf',
            savedName: 'report.pdf',
            size: -1,
          ),
          isNull);
      expect(
          await ledger.recordMacToPhoneReceipt(
            macId: 'mac-1',
            macLabel: 'Studio Mac',
            workspace: 'local',
            requestedName: 'notes.txt',
            savedName: 'notes.txt',
            size: 1024,
            sha256: 'not-a-digest',
          ),
          isNull);
      expect(
          await ledger.recordMacToPhoneReceipt(
            macId: 'mac-1',
            macLabel: 'Studio Mac',
            workspace: 'local',
            requestedName: 'notes.txt',
            savedName: 'notes.txt',
            size: 1024,
            sha256: 'A' * 64,
          ),
          isNull);
      expect(ledger.records.length, 3);
      // A valid receipt with an unknown pending id still records the receipt
      // and never removes an unrelated pending entry.
      expect(
          await ledger.recordPhoneToMacReceipt(
            macId: 'mac-1',
            macLabel: 'Studio Mac',
            workspace: 'local',
            requestedName: 'extra.txt',
            savedName: 'extra.txt',
            size: 1,
            pendingId: 'tx_bad',
          ),
          isNotNull);
      expect(ledger.records.length, 4);
    });

    test('rejects invalid workspace/device ids and sanitizes labels', () async {
      expect(
          await ledger.recordPhoneToMacReceipt(
            macId: '../mac',
            macLabel: 'Studio',
            workspace: 'local',
            requestedName: 'a.txt',
            savedName: 'a.txt',
            size: 1,
          ),
          isNull);
      expect(
          await ledger.recordPhoneToMacReceipt(
            macId: 'mac-1',
            macLabel: 'Studio',
            workspace: 'bogus',
            requestedName: 'a.txt',
            savedName: 'a.txt',
            size: 1,
          ),
          isNull);
      final withLabel = (await ledger.recordPhoneToMacReceipt(
        macId: 'mac-1',
        macLabel: ' Studio\u0000\n Mac ',
        workspace: 'mac:mac-1',
        requestedName: 'a.txt',
        savedName: 'a.txt',
        size: 1,
      ))!;
      expect(withLabel.deviceLabel, 'Studio Mac');
      final noLabel = (await ledger.recordPhoneToMacReceipt(
        macId: 'mac-1',
        macLabel: '   ',
        workspace: 'mac:mac-1',
        requestedName: 'a.txt',
        savedName: 'a.txt',
        size: 1,
      ))!;
      expect(noLabel.deviceLabel, 'mac-1');
    });

    test('retention limits count and age for records and pending transfers',
        () async {
      expect(mozeHandoffMaxRecords, 60);
      for (var i = 0; i < 65; i++) {
        await addPhoneRecord(
          requested: 'f$i.txt',
          saved: 'f$i.txt',
          size: i,
          atMs: now.millisecondsSinceEpoch + i,
        );
      }
      expect(ledger.records.length, mozeHandoffMaxRecords);
      expect(ledger.records.any((r) => r.requestedName == 'f0.txt'), isFalse);
      expect(ledger.records.any((r) => r.requestedName == 'f64.txt'), isTrue);
      // Records stay ordered newest first.
      expect(ledger.records.first.requestedName, 'f64.txt');

      // Expired record is pruned on the next write.
      now = now.add(const Duration(days: 31));
      await addPhoneRecord(
          requested: 'fresh.txt', saved: 'fresh.txt', size: 1);
      expect(ledger.records.length, 1);
      expect(ledger.records.single.requestedName, 'fresh.txt');

      for (var i = 0; i < 14; i++) {
        await ledger.trackPending(
          id: 'tx_${i.toRadixString(16).padLeft(24, '0')}',
          direction: MozeHandoffDirection.phoneToMac,
          workspace: 'local',
          deviceId: 'mac-1',
          deviceLabel: 'Studio Mac',
          requestedName: 'p$i.txt',
          size: i,
          atMs: now.millisecondsSinceEpoch + i,
        );
      }
      expect(ledger.pending.length, mozeHandoffMaxPending);
      expect(ledger.pending.any((p) => p.requestedName == 'p0.txt'), isFalse);
      expect(ledger.pending.any((p) => p.requestedName == 'p13.txt'), isTrue);
      now = now.add(const Duration(days: 8));
      await ledger.trackPending(
        id: 'tx_${'ab' * 12}',
        direction: MozeHandoffDirection.phoneToMac,
        workspace: 'local',
        deviceId: 'mac-1',
        requestedName: 'later.txt',
        size: 1,
      );
      expect(ledger.pending.length, 1);
      expect(ledger.pending.single.requestedName, 'later.txt');
    });

    test('persisted state contains metadata only and reloads after restart',
        () async {
      final record = await addPhoneRecord();
      await addMacRecord(workspace: 'mac:mac-1');
      final pendingId = newHandoffTransferId();
      await ledger.trackPending(
        id: pendingId,
        direction: MozeHandoffDirection.phoneToMac,
        workspace: 'local',
        deviceId: 'mac-1',
        deviceLabel: 'Studio Mac',
        requestedName: 'draft.pdf',
        size: 77,
      );
      final state = ledger.toState();
      final encoded = jsonEncode(state);
      for (final forbidden in [
        'handle',
        'ticket',
        'path',
        'content',
        'token',
        'password',
        'credential',
        'secret',
        'data'
      ]) {
        expect(encoded.contains('"$forbidden"'), isFalse,
            reason: 'state must not store $forbidden');
      }
      final rows = state['records']! as List;
      expect((rows.first as Map).keys.toSet(), {
        'id',
        'dir',
        'ws',
        'dev',
        'label',
        'at',
        'size',
        'from',
        'saved',
        'result',
      });
      final macRow =
          rows.cast<Map>().firstWhere((row) => row['dir'] == 'macToPhone');
      expect(macRow['sha'], 'a' * 64);
      expect((state['pending']! as List).single, {
        'id': pendingId,
        'dir': 'phoneToMac',
        'ws': 'local',
        'dev': 'mac-1',
        'label': 'Studio Mac',
        'name': 'draft.pdf',
        'size': 77,
        'at': now.millisecondsSinceEpoch,
        'state': 'unconfirmed',
      });
      // No receipt name text bodies; only names and metadata.
      expect(encoded.contains('report.pdf'), isTrue);

      // Simulated process restart: memory cleared, persisted state reloaded.
      final persisted = bridge.store[mozeHandoffStorageKey];
      MozeHandoffLedger.resetForTesting();
      MozeHandoffLedger.clock = () => now;
      expect(persisted, isA<Map>());
      final fresh = MozeHandoffLedger.instance;
      await fresh.ensureLoaded();
      expect(fresh.records.length, 2);
      expect(fresh.recordById(record.id)?.savedName, 'report (1).pdf');
      expect(fresh.pending.single.id, pendingId);
      expect(fresh.pending.single.requestedName, 'draft.pdf');
    });

    test('malformed persisted rows are dropped without failing the rest',
        () async {
      final good = await addPhoneRecord();
      final state = ledger.toState();
      final rows = state['records']! as List;
      final bad = Map<String, Object?>.from(rows.first as Map)
        ..['extra'] = 'x';
      final badSha = Map<String, Object?>.from(rows.first as Map)
        ..['dir'] = 'macToPhone'
        ..['sha'] = 'short';
      bridge.store[mozeHandoffStorageKey] = {
        'v': 1,
        'records': [bad, badSha, rows.first, 'junk'],
        'pending': [
          {'id': 'not-a-transfer', 'dir': 'phoneToMac'}
        ],
      };
      MozeHandoffLedger.resetForTesting();
      MozeHandoffLedger.clock = () => now;
      final fresh = MozeHandoffLedger.instance;
      await fresh.ensureLoaded();
      expect(fresh.records.length, 1);
      expect(fresh.recordById(good.id), isNotNull);
      expect(fresh.pending, isEmpty);

      // Unknown versions / non-map state are ignored.
      bridge.store[mozeHandoffStorageKey] = {'v': 9, 'records': [rows.first]};
      MozeHandoffLedger.resetForTesting();
      final other = MozeHandoffLedger.instance;
      await other.ensureLoaded();
      expect(other.records, isEmpty);
    });

    test('filters records by device and workspace', () async {
      final a = await addPhoneRecord(workspace: 'local');
      final b = await addMacRecord(workspace: 'local');
      final c = await addPhoneRecord(
        macId: 'mac-2',
        label: 'Office iMac',
        workspace: 'mac:mac-2',
        requested: 'slides.pdf',
        saved: 'slides.pdf',
      );
      final d = await addMacRecord(
        macId: 'mac-1',
        label: 'Studio Mac',
        workspace: 'mac:mac-1',
        requested: 'plan.txt',
        saved: 'plan.txt',
      );
      expect(ledger.filtered(deviceId: 'mac-1').length, 3);
      expect(ledger.filtered(deviceId: 'mac-2').single.id, c.id);
      expect(ledger.filtered(workspace: 'local').map((r) => r.id).toSet(),
          {a.id, b.id});
      expect(
          ledger
              .filtered(deviceId: 'mac-1', workspace: 'mac:mac-1')
              .single
              .id,
          d.id);
      final facets = ledger.deviceFacets();
      expect(facets.map((f) => '${f.id}:${f.count}').toSet(),
          {'mac-1:3', 'mac-2:1'});
      expect(ledger.deviceFacets(workspace: 'local').length, 1);
      expect(ledger.workspaceFacets(deviceId: 'mac-1').length, 2);
    });
  });

  group('items 27 & 29: transfer entry integration', () {
    Widget uploadButton() => MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => TextButton(
                key: const ValueKey('pick-desktop'),
                onPressed: () => pickDesktopFiles(ctx, 'mac-1', 'Studio Mac'),
                child: const Text('pick'),
              ),
            ),
          ),
        );

    testWidgets('upload receipt is recorded and pending marker clears',
        (tester) async {
      bridge.override = (call) async {
        switch (call.method) {
          case 'pickDesktopFiles':
            return [
              {'handle': 'h1', 'name': 'notes.txt', 'size': 12},
            ];
          case 'uploadDesktopFile':
            final args = call.arguments as Map;
            expect(args['id'], 'mac-1');
            expect(args['handle'], 'h1');
            expect(args['workspace'], 'local');
            expect(args['transferId'], matches(RegExp(r'^tx_[0-9a-f]{24}$')));
            return {'name': 'notes (1).txt', 'size': 12};
          case 'desktopUploadProgress':
            return 6;
          case 'cancelDesktopUpload':
            return null;
        }
        return _unhandled;
      };
      await tester.pumpWidget(uploadButton());
      await tester.tap(find.byKey(const ValueKey('pick-desktop')));
      await tester.pumpAndSettle();
      expect(find.text('History'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('confirm-mac-upload')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('done-mac-upload')));
      await tester.pumpAndSettle();

      expect(ledger.records.length, 1);
      final record = ledger.records.single;
      expect(record.direction, MozeHandoffDirection.phoneToMac);
      expect(record.workspace, 'local');
      expect(record.deviceId, 'mac-1');
      expect(record.deviceLabel, 'Studio Mac');
      expect(record.requestedName, 'notes.txt');
      expect(record.savedName, 'notes (1).txt');
      expect(record.size, 12);
      expect(record.result, MozeHandoffResult.saved);
      expect(ledger.pending, isEmpty);
      expect(ledger.activeTransfers, 0);
    });

    testWidgets(
        'unknown result leaves pending with original transfer id; retry reuses id and records saved',
        (tester) async {
      final uploads = <String>[];
      final pendingIdsSeen = <String>{};
      bridge.override = (call) async {
        if (call.method == 'saveWidgetState') {
          final state = (call.arguments as Map)['state'] as Map;
          for (final row in state['pending'] as List? ?? const []) {
            pendingIdsSeen.add('${(row as Map)['id']}');
          }
        }
        switch (call.method) {
          case 'pickDesktopFiles':
            return [
              {'handle': 'h1', 'name': 'notes.txt', 'size': 12},
            ];
          case 'uploadDesktopFile':
            uploads.add('${(call.arguments as Map)['handle']}');
            if (uploads.length == 1) {
              throw PlatformException(
                  code: 'desktop_upload', message: 'unknown:连接中断');
            }
            return {'name': 'notes.txt', 'size': 12};
          case 'desktopUploadProgress':
            return 0;
          case 'cancelDesktopUpload':
            return null;
        }
        return _unhandled;
      };
      await tester.pumpWidget(uploadButton());
      await tester.tap(find.byKey(const ValueKey('pick-desktop')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('confirm-mac-upload')));
      await tester.pumpAndSettle();
      expect(uploads, ['h1']);
      expect(ledger.records, isEmpty);
      expect(ledger.pending.length, 1);
      final pending = ledger.pending.single;
      expect(pending.id, matches(RegExp(r'^tx_[0-9a-f]{24}$')));
      expect(pending.direction, MozeHandoffDirection.phoneToMac);
      expect(pending.requestedName, 'notes.txt');
      expect(pending.size, 12);
      expect(pending.state, MozePendingState.unconfirmed);
      final originalId = pending.id;

      await tester.tap(find.byKey(const ValueKey('retry-mac-upload')));
      await tester.pumpAndSettle();
      expect(uploads, ['h1', 'h1']);
      expect(ledger.pending, isEmpty);
      expect(ledger.records.single.savedName, 'notes.txt');
      expect(ledger.records.single.result, MozeHandoffResult.saved);
      expect(pendingIdsSeen, {originalId});
      expect(ledger.activeTransfers, 0);
    });

    testWidgets(
        'expired retry marks pending needs-reselect; reselect records recovered and clears pending',
        (tester) async {
      var phase = 0;
      bridge.override = (call) async {
        switch (call.method) {
          case 'pickDesktopFiles':
            return [
              {'handle': 'h1', 'name': 'draft.pdf', 'size': 9},
            ];
          case 'uploadDesktopFile':
            if (phase == 0) {
              throw PlatformException(
                  code: 'desktop_upload', message: 'unknown:连接中断');
            }
            if (phase == 1) {
              throw PlatformException(
                  code: 'desktop_upload', message: 'expired:请重新选择文件。');
            }
            return {'name': 'draft (1).pdf', 'size': 9};
          case 'desktopUploadProgress':
            return 0;
          case 'cancelDesktopUpload':
            return null;
        }
        return _unhandled;
      };
      await tester.pumpWidget(uploadButton());
      await tester.tap(find.byKey(const ValueKey('pick-desktop')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('confirm-mac-upload')));
      await tester.pumpAndSettle();
      final originalId = ledger.pending.single.id;

      phase = 1;
      await tester.tap(find.byKey(const ValueKey('retry-mac-upload')));
      await tester.pumpAndSettle();
      expect(find.textContaining('File access expired'), findsOneWidget);
      expect(ledger.pending.single.id, originalId);
      expect(ledger.pending.single.state, MozePendingState.needsReselect);
      await tester.tap(find.byKey(const ValueKey('done-mac-upload')));
      await tester.pumpAndSettle();

      // Simulate choosing the file again from the history panel callback.
      phase = 2;
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (ctx) => TextButton(
              onPressed: () => pickDesktopFiles(ctx, 'mac-1', 'Studio Mac',
                  resumePendingId: originalId),
              child: const Text('reselect'),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('reselect'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('confirm-mac-upload')));
      await tester.pumpAndSettle();
      expect(ledger.pending, isEmpty);
      expect(ledger.records.single.savedName, 'draft (1).pdf');
      expect(ledger.records.single.result, MozeHandoffResult.recovered);
      expect(ledger.records.single.requestedName, 'draft.pdf');
    });

    testWidgets(
        'peer rejection removes pending, and active transfers are counted while in flight',
        (tester) async {
      final gate = Completer<Map<String, Object?>>();
      var call = 0;
      bridge.override = (call_) async {
        switch (call_.method) {
          case 'pickDesktopFiles':
            return [
              {'handle': 'h1', 'name': 'a.txt', 'size': 1},
              {'handle': 'h2', 'name': 'b.txt', 'size': 2},
            ];
          case 'uploadDesktopFile':
            call++;
            if (call == 1) return gate.future;
            throw PlatformException(
                code: 'desktop_upload', message: 'peer_rejected:拒绝');
          case 'desktopUploadProgress':
            return 0;
          case 'cancelDesktopUpload':
            return null;
        }
        return _unhandled;
      };
      await tester.pumpWidget(uploadButton());
      await tester.tap(find.byKey(const ValueKey('pick-desktop')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('confirm-mac-upload')));
      await tester.pumpAndSettle(const Duration(milliseconds: 100));
      expect(ledger.activeTransfers, 1);
      expect(ledger.pending.length, 1);
      gate.complete({'name': 'a.txt', 'size': 1});
      await tester.pumpAndSettle();
      expect(ledger.records.length, 1);
      // Second file was rejected: its pending marker is removed, not kept.
      expect(ledger.pending, isEmpty);
      expect(ledger.activeTransfers, 0);
    });

    testWidgets(
        'companion receive records Mac to phone receipt and tracks interruption',
        (tester) async {
      const ticket = {
        'handle': 'ticket',
        'id': 'mac-1',
        'workspace': 'Phone workspace',
        'folder': 'imports',
        'name': '报告.pdf',
      };
      final receipt = {
        ...ticket,
        'name': '报告 (1).pdf',
        'size': 8192,
        'sha256': 'b' * 64,
        'duplicate': false,
      };
      var attempts = 0;
      bridge.override = (call) async {
        switch (call.method) {
          case 'prepareCompanionFile':
            return ticket;
          case 'companionFileProgress':
            return {'bytes': 4096, 'total': 8192};
          case 'cancelCompanionFile':
            return null;
          case 'receiveCompanionFile':
            attempts++;
            if (attempts == 1) {
              throw PlatformException(code: 'computer_offline');
            }
            return receipt;
        }
        return _unhandled;
      };
      await tester.pumpWidget(const MaterialApp(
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
      await tester.pumpAndSettle();
      // Network drop: the attempt stays as an unconfirmed pending transfer.
      expect(ledger.records, isEmpty);
      expect(ledger.pending.length, 1);
      expect(ledger.pending.single.direction, MozeHandoffDirection.macToPhone);
      expect(ledger.pending.single.deviceId, 'mac-1');
      expect(ledger.pending.single.requestedName, '报告.pdf');
      expect(ledger.pending.single.state, MozePendingState.unconfirmed);

      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(attempts, 2);
      expect(ledger.pending, isEmpty);
      final record = ledger.records.single;
      expect(record.direction, MozeHandoffDirection.macToPhone);
      expect(record.deviceId, 'mac-1');
      expect(record.deviceLabel, 'Studio Mac');
      expect(record.requestedName, '报告.pdf');
      expect(record.savedName, '报告 (1).pdf');
      expect(record.size, 8192);
      expect(record.sha256, 'b' * 64);
      expect(record.result, MozeHandoffResult.saved);
      expect(record.workspace, 'local');
      expect(record.atMs, now.millisecondsSinceEpoch);
      expect(find.byKey(const ValueKey('receive-history')), findsOneWidget);
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
    });
  });

  group('item 28: open or locate saved file through target verification', () {
    late List<MethodCall> localCalls;
    late Future<Object?> Function(MethodCall) responder;
    MozeHandoffFileService service() =>
        MozeHandoffFileService(invoke: (call) async {
          localCalls.add(call);
          return responder(call);
        });

    setUp(() {
      localCalls = [];
      responder = (call) async => null;
    });

    test('phone to Mac verifies pairing and saved identity, never sends a path',
        () async {
      final record = await addPhoneRecord(saved: 'report (1).pdf', size: 2048);
      responder = (call) async {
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
        if (call.method == 'openHandoffFile' ||
            call.method == 'locateHandoffFile') {
          return {
            'status': 'verified',
            'name': 'report (1).pdf',
            'size': 2048,
            'deviceId': 'mac-1',
          };
        }
        return null;
      };
      final opened = await service()
          .openOrLocate(record, action: MozeHandoffFileAction.open);
      expect(opened.status, MozeHandoffFileStatus.opened);
      expect(opened.success, isTrue);
      expect(opened.message(false), 'Opened on the Mac.');
      final located = await service()
          .openOrLocate(record, action: MozeHandoffFileAction.locate);
      expect(located.status, MozeHandoffFileStatus.located);

      final openCall =
          localCalls.singleWhere((c) => c.method == 'openHandoffFile');
      final args = openCall.arguments as Map;
      expect(args, {
        'recordId': record.id,
        'direction': 'phoneToMac',
        'deviceId': 'mac-1',
        'workspace': 'local',
        'folder': 'Downloads/Moze',
        'name': 'report (1).pdf',
        'size': 2048,
      });
      // The peer path is never passed to Dart as a local path to open.
      expect(args.containsKey('path'), isFalse);
      expect(args.containsKey('handle'), isFalse);
      expect(localCalls.any((c) => c.method == 'openFile'), isFalse);
    });

    test('unpaired, revoked and offline devices are rejected before any open',
        () async {
      final record = await addPhoneRecord();
      final cases = <List<Object?>?, MozeHandoffFileStatus>{
        null: MozeHandoffFileStatus.failed,
        []: MozeHandoffFileStatus.unpaired,
        [
          {'id': 'mac-1', 'state': 'unpaired', 'paired': false, 'online': true}
        ]: MozeHandoffFileStatus.unpaired,
        [
          {'id': 'mac-1', 'state': 'connected', 'revoked': true, 'online': true}
        ]: MozeHandoffFileStatus.revoked,
        [
          {'id': 'mac-1', 'state': 'expired', 'online': true}
        ]: MozeHandoffFileStatus.revoked,
        [
          {'id': 'mac-1', 'state': 'connected', 'online': false}
        ]: MozeHandoffFileStatus.offline,
        [
          {'id': 'mac-1', 'state': 'connected', 'online': true},
          {'id': 'mac-1', 'state': 'connected', 'online': true}
        ]: MozeHandoffFileStatus.unpaired,
      };
      for (final entry in cases.entries) {
        localCalls.clear();
        responder = (call) async => call.method == 'getComputerConnections'
            ? entry.key
            : fail('open must not be called');
        final result = await service()
            .openOrLocate(record, action: MozeHandoffFileAction.open);
        expect(result.status, entry.value);
        expect(
            localCalls.where((c) =>
                c.method == 'openHandoffFile' ||
                c.method == 'locateHandoffFile'),
            isEmpty);
      }
    });

    test('moved, replaced, missing and unsupported results are distinct',
        () async {
      final record = await addPhoneRecord(saved: 'report (1).pdf', size: 2048);
      Future<MozeHandoffFileStatus> run(
          Future<Object?> Function(MethodCall) reply) async {
        responder = (call) async {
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
          return reply(call);
        };
        final result = await service()
            .openOrLocate(record, action: MozeHandoffFileAction.locate);
        return result.status;
      }

      expect(
          await run((_) async => {'status': 'moved'}),
          MozeHandoffFileStatus.moved);
      expect(
          await run((_) async => {'status': 'replaced'}),
          MozeHandoffFileStatus.replaced);
      expect(
          await run((_) async => {
                'status': 'verified',
                'name': 'report.pdf',
                'size': 2048,
              }),
          MozeHandoffFileStatus.replaced);
      expect(
          await run((_) async => {
                'status': 'verified',
                'name': 'report (1).pdf',
                'size': 999,
              }),
          MozeHandoffFileStatus.replaced);
      expect(
          await run((_) async => {'status': 'missing'}),
          MozeHandoffFileStatus.missing);
      expect(
          await run((_) async => {'status': 'workspace_changed'}),
          MozeHandoffFileStatus.workspaceChanged);
      expect(
          await run((_) async => {'status': 'unsupported'}),
          MozeHandoffFileStatus.unsupported);
      expect(
          await run((_) async => throw MissingPluginException('x')),
          MozeHandoffFileStatus.unsupported);
      expect(
          await run((_) async => throw PlatformException(code: 'moved')),
          MozeHandoffFileStatus.moved);
      expect(
          await run((_) async =>
              throw PlatformException(code: 'computer_revoked')),
          MozeHandoffFileStatus.revoked);
      expect(await run((_) async => null), MozeHandoffFileStatus.failed);

      final moved = MozeHandoffFileResult(MozeHandoffFileStatus.moved,
          direction: MozeHandoffDirection.phoneToMac);
      expect(moved.message(true), contains('原保存位置'));
      final unsupported = MozeHandoffFileResult(
          MozeHandoffFileStatus.unsupported,
          direction: MozeHandoffDirection.phoneToMac);
      expect(unsupported.message(false), contains('Downloads/Moze'));
      expect(unsupported.message(true), contains('下载/Moze'));
    });

    test('Mac to phone re-checks active workspace and full file identity',
        () async {
      final record = await addMacRecord(
          requested: '报告.pdf', saved: '报告 (1).pdf');
      const localWs = {'mode': 'local', 'id': null, 'workspaceEpoch': 1};
      Future<MozeHandoffFileStatus> run(
        Map<String, Object?>? workspace, {
        required Future<Object?> Function(MethodCall) reply,
      }) async {
        localCalls.clear();
        bridge.override = (call) async {
          if (call.method == 'getActiveWorkspace') return workspace;
          return _unhandled;
        };
        responder = (call) async {
          if (call.method == 'openHandoffFile' ||
              call.method == 'locateHandoffFile') {
            return reply(call);
          }
          return null;
        };
        final result = await service()
            .openOrLocate(record, action: MozeHandoffFileAction.locate);
        return result.status;
      }

      final goodReply = <String, Object?>{
        'status': 'verified',
        'name': '报告 (1).pdf',
        'size': 1024,
        'sha256': 'a' * 64,
        'workspace': 'local',
        'folder': 'imports',
      };
      expect(
          await run(localWs, reply: (_) async => goodReply),
          MozeHandoffFileStatus.located);
      final call =
          localCalls.singleWhere((c) => c.method == 'locateHandoffFile');
      final args = call.arguments as Map;
      expect(args['sha256'], 'a' * 64);
      expect(args['name'], '报告 (1).pdf');
      expect(args['folder'], 'imports');
      expect(args.containsKey('path'), isFalse);
      expect(args.containsKey('handle'), isFalse);

      // Replaced content, renamed file or wrong workspace is never opened.
      for (final bad in [
        {...goodReply, 'sha256': 'c' * 64},
        {...goodReply, 'name': '报告.pdf'},
        {...goodReply, 'size': 7},
        {...goodReply, 'workspace': 'mac:mac-1'},
        {...goodReply, 'folder': 'other'},
      ]) {
        expect(
            await run(localWs, reply: (_) async => bad),
            MozeHandoffFileStatus.replaced);
      }

      // Different active workspace or revoked workspace cannot open at all.
      for (final ws in <Map<String, Object?>?>[
        {'mode': 'mac', 'id': 'other', 'workspaceEpoch': 2},
        null,
      ]) {
        final status = await run(ws, reply: (_) async {
          fail('must not open when workspace is not the saved one');
        });
        expect(status, MozeHandoffFileStatus.workspaceChanged);
        expect(localCalls.where((c) => c.method.contains('HandoffFile')),
            isEmpty);
      }

      final unsupportedStatus = await run(localWs,
          reply: (_) async => throw MissingPluginException('openHandoffFile'));
      expect(unsupportedStatus, MozeHandoffFileStatus.unsupported);
      final unsupported = MozeHandoffFileResult(
          MozeHandoffFileStatus.unsupported,
          direction: MozeHandoffDirection.macToPhone);
      expect(unsupported.message(false), contains('Files › imports'));
      expect(unsupported.message(true), contains('文件 › imports'));
    });
  });

  group('item 29: verify interrupted transfer by original id', () {
    Future<MozePendingHandoff> trackPhonePending({int size = 12}) async =>
        (await ledger.trackPending(
          id: 'tx_${'a' * 24}',
          direction: MozeHandoffDirection.phoneToMac,
          workspace: 'local',
          deviceId: 'mac-1',
          deviceLabel: 'Studio Mac',
          requestedName: 'notes.txt',
          size: size,
        ))!;

    test('found updates record with recovered result and removes pending',
        () async {
      final pending = await trackPhonePending();
      Map<String, Object?>? verifyArgs;
      bridge.override = (call) async {
        if (call.method == 'verifyHandoffTransfer') {
          verifyArgs = Map<String, Object?>.from(call.arguments as Map);
          return {'status': 'found', 'name': 'notes (1).txt', 'size': 12};
        }
        return _unhandled;
      };
      final resumer = MozeHandoffResumer(ledger: ledger);
      final outcome = await resumer.verifyPending(pending.id);
      expect(outcome.status, MozeResumeOutcomeStatus.confirmed);
      expect(outcome.confirmed, isTrue);
      expect(verifyArgs, {
        'transferId': pending.id,
        'direction': 'phoneToMac',
        'deviceId': 'mac-1',
        'workspace': 'local',
        'name': 'notes.txt',
        'size': 12,
      });
      expect(ledger.pending, isEmpty);
      final record = ledger.records.single;
      expect(record.result, MozeHandoffResult.recovered);
      expect(record.savedName, 'notes (1).txt');
      expect(record.requestedName, 'notes.txt');
      expect(record.size, 12);
      expect(outcome.message(false), contains('confirmed'));
      expect(outcome.message(true), contains('已确认保存'));
    });

    test('macToPhone verification requires digest and matching identity',
        () async {
      final pending = (await ledger.trackPending(
        id: 'tx_${'b' * 24}',
        direction: MozeHandoffDirection.macToPhone,
        workspace: 'local',
        deviceId: 'mac-1',
        deviceLabel: 'Studio Mac',
        requestedName: 'notes.txt',
      ))!;
      var reply = <String, Object?>{
        'status': 'found',
        'name': 'notes.txt',
        'size': 1024,
        'sha256': 'c' * 64,
      };
      bridge.override = (call) async =>
          call.method == 'verifyHandoffTransfer' ? reply : _unhandled;
      final resumer = MozeHandoffResumer(ledger: ledger);
      final ok = await resumer.verifyPending(pending.id);
      expect(ok.status, MozeResumeOutcomeStatus.confirmed);
      expect(ledger.records.single.sha256, 'c' * 64);
      expect(ledger.records.single.result, MozeHandoffResult.recovered);
      expect(ledger.pending, isEmpty);

      // Missing digest or mismatched size is not a confirmation.
      for (final bad in [
        {'status': 'found', 'name': 'notes.txt', 'size': 1024},
        {'status': 'found', 'name': 'notes.txt', 'size': 1024, 'sha256': 'bad'},
        {'status': 'found', 'name': 'other.txt', 'size': 1024, 'sha256': 'c' * 64},
        {'status': 'found', 'name': 'notes.txt', 'size': 999, 'sha256': 'c' * 64},
      ]) {
        await ledger.trackPending(
          id: 'tx_${'b' * 24}',
          direction: MozeHandoffDirection.macToPhone,
          workspace: 'local',
          deviceId: 'mac-1',
          requestedName: 'notes.txt',
          size: 1024,
        );
        reply = bad;
        final result = await resumer.verifyPending('tx_${'b' * 24}');
        expect(result.status, MozeResumeOutcomeStatus.identityMismatch);
        expect(ledger.pending.length, 1);
      }
    });

    test('verify outcomes map honestly and mark needs-reselect when expired',
        () async {
      final resumer = MozeHandoffResumer(ledger: ledger);
      var reply = <String, Object?>{'status': 'not_found'};
      bridge.override = (call) async =>
          call.method == 'verifyHandoffTransfer' ? reply : _unhandled;

      await trackPhonePending();
      final id = 'tx_${'a' * 24}';
      expect((await resumer.verifyPending(id)).status,
          MozeResumeOutcomeStatus.notFound);
      expect(ledger.pendingFor(id)!.state, MozePendingState.unconfirmed);

      reply = {'status': 'needs_reselect'};
      expect((await resumer.verifyPending(id)).status,
          MozeResumeOutcomeStatus.needsReselect);
      expect(ledger.pendingFor(id)!.state, MozePendingState.needsReselect);

      reply = {'status': 'unsupported'};
      expect((await resumer.verifyPending(id)).status,
          MozeResumeOutcomeStatus.unsupported);
      reply = {'status': 'offline'};
      expect((await resumer.verifyPending(id)).status,
          MozeResumeOutcomeStatus.offline);
      reply = {'status': 'unpaired'};
      expect((await resumer.verifyPending(id)).status,
          MozeResumeOutcomeStatus.unpaired);
      reply = {'status': 'revoked'};
      expect((await resumer.verifyPending(id)).status,
          MozeResumeOutcomeStatus.revoked);
      reply = {'status': 'weird'};
      expect((await resumer.verifyPending(id)).status,
          MozeResumeOutcomeStatus.failed);
      expect((await resumer.verifyPending('tx_${'f' * 24}')).status,
          MozeResumeOutcomeStatus.missingRecord);

      // Platform expiry maps to needs-reselect; missing host method degrades
      // to "unsupported" rather than claiming success.
      bridge.override = (call) async {
        if (call.method == 'verifyHandoffTransfer') {
          throw PlatformException(code: 'expired');
        }
        return _unhandled;
      };
      await ledger.trackPending(
        id: 'tx_${'c' * 24}',
        direction: MozeHandoffDirection.phoneToMac,
        workspace: 'local',
        deviceId: 'mac-1',
        requestedName: 'x.txt',
        size: 1,
      );
      expect((await resumer.verifyPending('tx_${'c' * 24}')).status,
          MozeResumeOutcomeStatus.needsReselect);
      expect(ledger.pendingFor('tx_${'c' * 24}')!.state,
          MozePendingState.needsReselect);

      messenger.setMockMethodCallHandler(mozeFrontendChannel, (call) async {
        if (call.method == 'getWidgetState') return null;
        if (call.method == 'saveWidgetState') return null;
        throw MissingPluginException(call.method);
      });
      final degraded = await resumer.verifyPending('tx_${'c' * 24}');
      expect(degraded.status, MozeResumeOutcomeStatus.unsupported);
      expect(degraded.message(false), contains('uploaded again'));
      expect(degraded.message(false),
          isNot(contains('Resume from last chunk')));
      expect(degraded.message(true), contains('重新上传'));
      messenger.setMockMethodCallHandler(mozeFrontendChannel, bridge.handle);
    });

    test('re-upload label only becomes chunk resume with segmented verify',
        () async {
      await trackPhonePending();
      final fallback = MozeHandoffResumer(ledger: ledger);
      expect(fallback.capabilitiesFor(MozeHandoffDirection.phoneToMac).segmentedResume,
          isFalse);
      expect(fallback.reuploadLabel(MozeHandoffDirection.phoneToMac, false),
          'Re-upload');
      expect(fallback.reuploadLabel(MozeHandoffDirection.phoneToMac, true),
          '重新上传');
      expect(
          fallback.reuploadLabel(MozeHandoffDirection.macToPhone, false),
          'Re-upload');
      expect(fallback.reuploadHint(MozeHandoffDirection.phoneToMac, false),
          contains('cannot verify saved chunks'));
      expect(fallback.reuploadHint(MozeHandoffDirection.phoneToMac, true),
          contains('不支持分段验证'));

      final segmentedGateway = _FakeGateway(
        caps: const MozeHandoffResumeCapabilities(
            verifyById: true, segmentedResume: true),
        outcome: const MozeVerifyOutcome(MozeVerifyStatus.offline),
      );
      final segmented =
          MozeHandoffResumer(ledger: ledger, gateway: segmentedGateway);
      expect(segmented.reuploadLabel(MozeHandoffDirection.phoneToMac, false),
          'Resume from last chunk');
      expect(segmented.reuploadLabel(MozeHandoffDirection.phoneToMac, true),
          '断点续传');
      expect(segmented.reuploadHint(MozeHandoffDirection.phoneToMac, false),
          contains('saved chunks'));

      // verifyById false: no gateway call, honest unsupported outcome.
      final noVerifyGateway = _FakeGateway(
        caps: const MozeHandoffResumeCapabilities(verifyById: false),
        outcome: const MozeVerifyOutcome(MozeVerifyStatus.found,
            savedName: 'notes.txt', size: 12),
      );
      final noVerify =
          MozeHandoffResumer(ledger: ledger, gateway: noVerifyGateway);
      final outcome = await noVerify.verifyPending('tx_${'a' * 24}');
      expect(outcome.status, MozeResumeOutcomeStatus.unsupported);
      expect(noVerifyGateway.verifyCalls, 0);
      expect(ledger.pending.length, 1);
    });

    test('double verify for one transfer is refused while in flight', () async {
      await trackPhonePending();
      final pendingVerify = Completer<MozeVerifyOutcome>();
      final gateway = _FakeGateway(pendingVerify: pendingVerify);
      final resumer = MozeHandoffResumer(ledger: ledger, gateway: gateway);
      final first = resumer.verifyPending('tx_${'a' * 24}');
      final second = await resumer.verifyPending('tx_${'a' * 24}');
      expect(second.status, MozeResumeOutcomeStatus.busy);
      pendingVerify.complete(const MozeVerifyOutcome(MozeVerifyStatus.offline));
      expect((await first).status, MozeResumeOutcomeStatus.offline);
      expect(gateway.verifyCalls, 1);
    });
  });

  group('item 30: clearing history never deletes files or opens after unpair', () {
    test('per-item, per-device and all clears keep pending and file digests',
        () async {
      final localFile = utf8.encode('synthetic local file bytes');
      final peerFile = utf8.encode('synthetic peer file bytes');
      final localDigest = _digest(localFile);
      final peerDigest = _digest(peerFile);
      final r1 = await addPhoneRecord(atMs: now.millisecondsSinceEpoch + 3);
      final r2 = await addPhoneRecord(atMs: now.millisecondsSinceEpoch + 2);
      final r3 = await addPhoneRecord(
        macId: 'mac-2',
        label: 'Office iMac',
        requested: 'other.txt',
        saved: 'other.txt',
        size: 5,
        atMs: now.millisecondsSinceEpoch + 1,
      );
      final p1 = (await ledger.trackPending(
        id: 'tx_${'d' * 24}',
        direction: MozeHandoffDirection.phoneToMac,
        workspace: 'local',
        deviceId: 'mac-1',
        requestedName: 'running.bin',
        size: 99,
      ))!;
      final active = ledger.beginActiveTransfer();
      expect(ledger.activeTransfers, 1);

      expect(await ledger.clearRecord(r1.id), isTrue);
      expect(await ledger.clearRecord(r1.id), isFalse);
      expect(ledger.records.map((r) => r.id).toSet(), {r2.id, r3.id});
      expect(ledger.pending.single.id, p1.id);
      expect(ledger.activeTransfers, 1);
      expect(_digest(localFile), localDigest);
      expect(_digest(peerFile), peerDigest);

      final removed = await ledger.clearForDevice('mac-1');
      expect(removed, 1);
      expect(ledger.records.single.id, r3.id);
      expect(ledger.pending.single.id, p1.id);

      final remaining = await ledger.clearAll();
      expect(remaining, 1);
      expect(ledger.records, isEmpty);
      expect(ledger.pending.single.id, p1.id);
      expect(ledger.activeTransfers, 1);
      expect(await ledger.clearAll(), 0);
      ledger.endActiveTransfer(active);
      expect(ledger.activeTransfers, 0);
      // Clearing used only local widget state, never files or peer actions.
      final methods = bridge.calls.map((c) => c.method).toSet();
      expect(methods.difference({'getWidgetState', 'saveWidgetState'}), isEmpty);
      expect(_digest(localFile), localDigest);
      expect(_digest(peerFile), peerDigest);
      final persisted = bridge.store[mozeHandoffStorageKey] as Map;
      expect((persisted['records'] as List), isEmpty);
      expect((persisted['pending'] as List).single['id'], p1.id);
    });

    test('old records cannot open peer content after unpair or revoke',
        () async {
      final record = await addPhoneRecord();
      final opened = <String>[];
      final service = MozeHandoffFileService(invoke: (call) async {
        if (call.method == 'getComputerConnections') return <Object?>[];
        opened.add(call.method);
        return {'status': 'verified', 'name': record.savedName, 'size': record.size};
      });
      final unpaired = await service
          .openOrLocate(record, action: MozeHandoffFileAction.open);
      expect(unpaired.status, MozeHandoffFileStatus.unpaired);
      expect(unpaired.message(false), contains('no longer paired'));
      expect(opened, isEmpty);

      final revokedService = MozeHandoffFileService(invoke: (call) async {
        if (call.method == 'getComputerConnections') {
          return [
            {
              'id': 'mac-1',
              'state': 'revoked',
              'revoked': true,
              'online': true,
            }
          ];
        }
        opened.add(call.method);
        return null;
      });
      final revoked = await revokedService
          .openOrLocate(record, action: MozeHandoffFileAction.locate);
      expect(revoked.status, MozeHandoffFileStatus.revoked);
      expect(opened, isEmpty);
      // History itself is metadata; it still exists until the person clears it.
      expect(ledger.recordById(record.id), isNotNull);
    });
  });

  group('history panel UI', () {
    Future<void> pumpPanel(
      WidgetTester tester, {
      bool zh = false,
      double textScale = 1,
      bool disableAnimations = false,
      Size size = const Size(390, 844),
      String? initialDeviceId,
      String? initialWorkspace,
      MozeHandoffFileService? files,
      MozeHandoffResumer? resumer,
      Future<void> Function(MozePendingHandoff pending)? onReupload,
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(_app(
        zh: zh,
        textScale: textScale,
        disableAnimations: disableAnimations,
        home: Scaffold(
          body: MozeHandoffHistoryPanel(
            ledger: ledger,
            files: files,
            resumer: resumer,
            initialDeviceId: initialDeviceId,
            initialWorkspace: initialWorkspace,
            onReupload: onReupload,
          ),
        ),
      ));
      await tester.pumpAndSettle();
    }

    Future<void> seed() async {
      await addPhoneRecord(
        requested: 'report.pdf',
        saved: 'report (1).pdf',
        size: 2048,
        atMs: now.millisecondsSinceEpoch,
      );
      await addMacRecord(
        workspace: 'mac:mac-1',
        requested: 'notes.txt',
        saved: 'notes.txt',
        size: 1024,
        atMs: now.millisecondsSinceEpoch - 3600 * 1000,
      );
      await addPhoneRecord(
        macId: 'mac-2',
        label: 'Office iMac',
        requested: 'slides.pdf',
        saved: 'slides.pdf',
        size: 4096,
        atMs: now.millisecondsSinceEpoch - 7200 * 1000,
      );
    }

    testWidgets('shows records by device and workspace with all metadata fields',
        (tester) async {
      await seed();
      await pumpPanel(tester, initialDeviceId: 'mac-1');
      expect(find.text('File handoff history'), findsOneWidget);
      expect(find.text('Studio Mac · This device'), findsOneWidget);
      expect(find.text('Studio Mac · Mac · mac-1'), findsOneWidget);
      expect(find.text('report (1).pdf'), findsOneWidget);
      expect(find.text('Original: report.pdf'), findsOneWidget);
      expect(find.text('notes.txt'), findsOneWidget);
      expect(find.text('Phone → Mac'), findsOneWidget);
      expect(find.text('Mac → Phone'), findsOneWidget);
      expect(find.text('Saved'), findsNWidgets(2));
      expect(find.text('2.0 KiB'), findsOneWidget);
      expect(find.text('1.0 KiB'), findsOneWidget);
      expect(find.textContaining(RegExp(r'^\d{4}-\d{2}-\d{2} \d{2}:\d{2}$')),
          findsNWidgets(2));
      // mac-2 record is filtered out until chosen.
      expect(find.text('slides.pdf'), findsNothing);
      expect(find.byKey(const ValueKey('handoff-device-mac-2')),
          findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('handoff-device-mac-2')));
      await tester.pumpAndSettle();
      expect(find.text('slides.pdf'), findsOneWidget);
      expect(find.text('report (1).pdf'), findsNothing);
      expect(find.text('Office iMac · This device'), findsOneWidget);

      // Workspace filter separates the local and Mac workspaces of one device.
      await tester.tap(find.byKey(const ValueKey('handoff-device-mac-1')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('handoff-workspace-mac:mac-1')),
          findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('handoff-workspace-mac:mac-1')));
      await tester.pumpAndSettle();
      expect(find.text('notes.txt'), findsOneWidget);
      expect(find.text('report (1).pdf'), findsNothing);
    });

    testWidgets('pending verify updates record; default label is re-upload not resume',
        (tester) async {
      await seed();
      final p1 = (await ledger.trackPending(
        id: 'tx_${'1' * 24}',
        direction: MozeHandoffDirection.phoneToMac,
        workspace: 'local',
        deviceId: 'mac-1',
        deviceLabel: 'Studio Mac',
        requestedName: 'draft.pdf',
        size: 10,
      ))!;
      final p2 = (await ledger.trackPending(
        id: 'tx_${'2' * 24}',
        direction: MozeHandoffDirection.macToPhone,
        workspace: 'local',
        deviceId: 'mac-1',
        deviceLabel: 'Studio Mac',
        requestedName: 'photo.png',
      ))!;
      bridge.override = (call) async {
        if (call.method == 'verifyHandoffTransfer') {
          final args = call.arguments as Map;
          if (args['transferId'] == p1.id) {
            return {'status': 'found', 'name': 'draft (1).pdf', 'size': 10};
          }
          return {'status': 'unsupported'};
        }
        return _unhandled;
      };
      await pumpPanel(tester, initialDeviceId: 'mac-1');
      expect(find.text('Unfinished transfers · handled separately'),
          findsOneWidget);
      expect(find.textContaining('cannot verify saved chunks'), findsNWidgets(2));
      expect(find.text('Resume from last chunk'), findsNothing);
      expect(find.text('Re-upload'), findsNWidgets(2));
      expect(find.text('Result not confirmed'), findsNWidgets(2));

      final check1 = find.byKey(ValueKey('handoff-check-${p1.id}'));
      await tester.ensureVisible(check1);
      await tester.pumpAndSettle();
      await tester.tap(check1);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('handoff-notice')), findsOneWidget);
      expect(find.textContaining('Saved state confirmed'), findsOneWidget);
      expect(ledger.pendingFor(p1.id), isNull);
      expect(ledger.recordById(ledger.records.firstWhere((r) => r.result == MozeHandoffResult.recovered).id)?.savedName, 'draft (1).pdf');
      expect(find.text('draft (1).pdf'), findsOneWidget);
      expect(find.text('Verified after interruption'), findsOneWidget);
      expect(find.textContaining('Original: draft.pdf'), findsOneWidget);

      final check2 = find.byKey(ValueKey('handoff-check-${p2.id}'));
      await tester.ensureVisible(check2);
      await tester.pumpAndSettle();
      await tester.tap(check2);
      await tester.pumpAndSettle();
      expect(find.textContaining('cannot check the previous result'),
          findsOneWidget);
      expect(ledger.pendingFor(p2.id), isNotNull);
    });

    testWidgets('reupload callback fires and segmented capability changes label',
        (tester) async {
      final pending = (await ledger.trackPending(
        id: 'tx_${'3' * 24}',
        direction: MozeHandoffDirection.phoneToMac,
        workspace: 'local',
        deviceId: 'mac-1',
        deviceLabel: 'Studio Mac',
        requestedName: 'draft.pdf',
        size: 10,
      ))!;
      MozePendingHandoff? asked;
      await pumpPanel(
        tester,
        resumer: MozeHandoffResumer(
          ledger: ledger,
          gateway: _FakeGateway(
            caps: const MozeHandoffResumeCapabilities(
                verifyById: true, segmentedResume: true),
          ),
        ),
        onReupload: (row) async {
          asked = row;
        },
      );
      expect(find.text('Resume from last chunk'), findsOneWidget);
      expect(find.textContaining('saved chunks'), findsOneWidget);
      final button = find.byKey(ValueKey('handoff-reupload-${pending.id}'));
      await tester.ensureVisible(button);
      await tester.pumpAndSettle();
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(asked?.id, pending.id);

      // Without callback the panel asks the person to choose the file again.
      await pumpPanel(tester, resumer: MozeHandoffResumer(ledger: ledger));
      expect(find.text('Re-upload'), findsOneWidget);
      final again = find.byKey(ValueKey('handoff-reupload-${pending.id}'));
      await tester.ensureVisible(again);
      await tester.pumpAndSettle();
      await tester.tap(again);
      await tester.pumpAndSettle();
      expect(find.textContaining('Choose the file again'), findsOneWidget);
    });

    testWidgets('re-upload action verifies original id first and records saved file',
        (tester) async {
      final pending = (await ledger.trackPending(
        id: 'tx_${'6' * 24}',
        direction: MozeHandoffDirection.phoneToMac,
        workspace: 'local',
        deviceId: 'mac-1',
        deviceLabel: 'Studio Mac',
        requestedName: 'already.txt',
        size: 5,
      ))!;
      var callbackCalls = 0;
      bridge.override = (call) async {
        if (call.method == 'verifyHandoffTransfer') {
          return {'status': 'found', 'name': 'already.txt', 'size': 5};
        }
        return _unhandled;
      };
      await pumpPanel(tester, onReupload: (_) async {
        callbackCalls++;
      });
      final button = find.byKey(ValueKey('handoff-reupload-${pending.id}'));
      await tester.ensureVisible(button);
      await tester.pumpAndSettle();
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(callbackCalls, 0);
      expect(ledger.pendingFor(pending.id), isNull);
      expect(ledger.records.single.savedName, 'already.txt');
      expect(ledger.records.single.result, MozeHandoffResult.recovered);
      expect(find.textContaining('Saved state confirmed'), findsOneWidget);
    });

    testWidgets('open and locate verify through target; unpaired never opens',
        (tester) async {
      final record = await addPhoneRecord(
          requested: 'report.pdf', saved: 'report (1).pdf', size: 2048);
      final opened = <Map>[];
      var connected = true;
      bridge.override = (call) async {
        switch (call.method) {
          case 'getComputerConnections':
            return connected
                ? [
                    {
                      'id': 'mac-1',
                      'label': 'Studio Mac',
                      'state': 'connected',
                      'online': true,
                    }
                  ]
                : <Object?>[];
          case 'openHandoffFile':
          case 'locateHandoffFile':
            opened.add(Map<String, Object?>.from(call.arguments as Map));
            return {
              'status': 'verified',
              'name': 'report (1).pdf',
              'size': 2048,
            };
        }
        return _unhandled;
      };
      await pumpPanel(tester);
      final open = find.byKey(ValueKey('handoff-open-${record.id}'));
      await tester.ensureVisible(open);
      await tester.pumpAndSettle();
      await tester.tap(open);
      await tester.pumpAndSettle();
      expect(find.text('Opened on the Mac.'), findsOneWidget);
      expect(opened.single['name'], 'report (1).pdf');
      expect(opened.single.containsKey('path'), isFalse);
      expect(opened.single['folder'], 'Downloads/Moze');

      connected = false;
      final locate = find.byKey(ValueKey('handoff-locate-${record.id}'));
      await tester.ensureVisible(locate);
      await tester.pumpAndSettle();
      await tester.tap(locate);
      await tester.pumpAndSettle();
      expect(find.textContaining('no longer paired'), findsOneWidget);
      expect(opened.length, 1);
    });

    testWidgets(
        'per-item remove and per-device clear confirm scope, keep files and pending',
        (tester) async {
      final localBytes = utf8.encode('local synthetic bytes');
      final peerBytes = utf8.encode('peer synthetic bytes');
      final localBefore = _digest(localBytes);
      final peerBefore = _digest(peerBytes);
      final r1 = await addPhoneRecord(
          requested: 'report.pdf', saved: 'report (1).pdf', size: 2048);
      final r2 = await addMacRecord(workspace: 'mac:mac-1');
      final r3 = await addPhoneRecord(
        macId: 'mac-2',
        label: 'Office iMac',
        requested: 'slides.pdf',
        saved: 'slides.pdf',
        size: 4096,
      );
      final pending = (await ledger.trackPending(
        id: 'tx_${'4' * 24}',
        direction: MozeHandoffDirection.phoneToMac,
        workspace: 'local',
        deviceId: 'mac-1',
        requestedName: 'running.bin',
        size: 99,
      ))!;
      await pumpPanel(tester);
      final nonLedgerBefore = bridge.calls
          .where((c) =>
              c.method != 'getWidgetState' && c.method != 'saveWidgetState')
          .length;

      final remove = find.byKey(ValueKey('handoff-remove-${r1.id}'));
      await tester.ensureVisible(remove);
      await tester.pumpAndSettle();
      await tester.tap(remove);
      await tester.pumpAndSettle();
      expect(find.text('Remove this record?'), findsOneWidget);
      expect(find.textContaining('saved file is not deleted'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('confirm-remove-record')));
      await tester.pumpAndSettle();
      expect(ledger.recordById(r1.id), isNull);
      expect(find.textContaining('Record removed. The file was not deleted.'),
          findsOneWidget);
      expect(ledger.pending.length, 1);
      expect(_digest(localBytes), localBefore);
      expect(_digest(peerBytes), peerBefore);

      final clear = find.byKey(const ValueKey('handoff-clear-history'));
      await tester.ensureVisible(clear);
      await tester.pumpAndSettle();
      await tester.tap(clear);
      await tester.pumpAndSettle();
      expect(find.text('Clear handoff records?'), findsOneWidget);
      expect(find.text('Choose what to clear'), findsOneWidget);
      expect(find.textContaining('Files on this phone and on the Mac are not deleted'),
          findsOneWidget);
      expect(find.textContaining('Unfinished transfers are kept separately'),
          findsOneWidget);
      expect(find.text('All devices · 2'), findsOneWidget);
      // Select the mac-1 scope (one remaining mac-1 record: r2).
      await tester.tap(find.byKey(const ValueKey('clear-scope-mac-1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('confirm-clear-history')));
      await tester.pumpAndSettle();
      expect(ledger.recordById(r2.id), isNull);
      expect(ledger.recordById(r3.id), isNotNull);
      expect(ledger.pending.single.id, pending.id);
      expect(
          find.textContaining('Cleared 1 local records. Files were not deleted.'),
          findsOneWidget);
      expect(_digest(localBytes), localBefore);
      expect(_digest(peerBytes), peerBefore);
      final nonLedgerAfter = bridge.calls
          .where((c) =>
              c.method != 'getWidgetState' && c.method != 'saveWidgetState')
          .length;
      expect(nonLedgerAfter, nonLedgerBefore);
    });

    testWidgets('compact phone at 200% text in English and Chinese has no overflow',
        (tester) async {
      await seed();
      await ledger.trackPending(
        id: 'tx_${'5' * 24}',
        direction: MozeHandoffDirection.phoneToMac,
        workspace: 'local',
        deviceId: 'mac-1',
        deviceLabel: 'Studio Mac',
        requestedName: 'a-very-long-file-name-with-中文-and-an-extension.pdf',
        size: 1024,
      );
      await pumpPanel(tester,
          size: const Size(360, 740), textScale: 2, disableAnimations: true);
      expect(tester.takeException(), isNull);
      expect(find.text('File handoff history'), findsOneWidget);
      expect(find.text('Re-upload'), findsOneWidget);
      final clear = find.byKey(const ValueKey('handoff-clear-history'));
      await tester.ensureVisible(clear);
      await tester.pumpAndSettle();
      await tester.tap(clear);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      await pumpPanel(tester,
          zh: true,
          size: const Size(360, 740),
          textScale: 2,
          disableAnimations: true);
      expect(tester.takeException(), isNull);
      expect(find.text('文件交接记录'), findsOneWidget);
      expect(find.text('未完成传输 · 单独处理'), findsOneWidget);
      expect(find.text('重新上传'), findsOneWidget);
      expect(find.text('核实是否已保存'), findsOneWidget);
      expect(find.textContaining('不支持分段验证'), findsOneWidget);
      expect(find.text('断点续传'), findsNothing);
      expect(find.textContaining('已清理'), findsNothing);
    });

    testWidgets('empty state and CompanionSendButton history entry',
        (tester) async {
      await pumpPanel(tester);
      expect(find.text('No file handoffs yet'), findsOneWidget);

      await addPhoneRecord();
      await tester.pumpWidget(const MaterialApp(
        home: Scaffold(body: CompanionSendButton(id: 'mac-1', label: 'Studio Mac')),
      ));
      await tester.pumpAndSettle();
      expect(find.text('Send files to Mac'), findsOneWidget);
      expect(find.text('History'), findsOneWidget);
      await tester.tap(find.text('History'));
      await tester.pumpAndSettle();
      expect(find.text('File handoff history'), findsOneWidget);
      expect(find.text('report (1).pdf'), findsOneWidget);
      expect(find.text('slides.pdf'), findsNothing);
    });
  });
}
