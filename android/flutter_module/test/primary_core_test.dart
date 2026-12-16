import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmausbot_flutter/core/moze_bridge.dart';
import 'package:openmausbot_flutter/primary_core.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const phone = PrimaryCore(peerId: 'phone_1');
  const computer =
      PrimaryCore(mode: PrimaryMode.computerFirst, peerId: 'mac-A');
  const mac = {'id': 'mac-A', 'state': 'connected', 'online': true};
  const reverse = {
    'id': 'phone_1',
    'state': 'connected',
    'reverseAuthorized': true,
    'protocol': 1,
    'capabilities': ['workspace.read']
  };
  tearDown(() => messenger.setMockMethodCallHandler(mozeFrontendChannel, null));

  test('an upgrade reads only the preference; it never mounts the sole peer',
      () async {
    final calls = <String>[];
    messenger.setMockMethodCallHandler(mozeFrontendChannel, (call) async {
      calls.add(call.method);
      return null;
    });
    final fresh = await PrimaryCore.load();
    expect(fresh.valid, isTrue);
    expect(fresh.hasPreference, isFalse);
    expect(fresh.mode, PrimaryMode.phoneFirst);
    expect(fresh.peerId, isNull);
    final desktop = fresh.resolve(isMac: true, peers: [reverse]);
    expect(desktop.isRemote, isTrue);
    expect(desktop.health, PrimaryHealth.unpaired);
    expect(desktop.canOpen, isFalse);
    expect(desktop.requiresProbe, isFalse);
    final mobile = fresh.resolve(isMac: false, peers: [mac]);
    expect(mobile.isRemote, isFalse);
    expect(mobile.peerId, isNull);
    expect(mobile.canOpen, isTrue);
    expect(calls, ['getPrimaryCore']);
  });

  test('only the explicit, versioned preference crosses the bridge', () async {
    final writes = <Object?>[];
    messenger.setMockMethodCallHandler(mozeFrontendChannel, (call) async {
      switch (call.method) {
        case 'getPrimaryCore':
          return writes.last;
        case 'setPrimaryCore':
          writes.add(call.arguments);
          return true;
        default:
          fail('Unexpected side effect: ${call.method}');
      }
    });
    for (final input in [computer, phone, const PrimaryCore()]) {
      expect(await input.save(), isTrue);
      final restored = await PrimaryCore.load();
      expect(restored.hasPreference, isTrue);
      expect(restored.mode, input.mode);
      expect(restored.peerId, input.peerId);
    }
    expect(writes, [
      {'version': 1, 'mode': 'computerFirst', 'peerId': 'mac-A'},
      {'version': 1, 'mode': 'phoneFirst', 'peerId': 'phone_1'},
      {'version': 1, 'mode': 'phoneFirst'},
    ]);
    final local = PrimaryCore.fromMap(
        {'version': 1, 'mode': 'computerFirst', 'peerId': null});
    expect(local.resolve(isMac: true, peers: []).canOpen, isTrue);
    expect(local.resolve(isMac: false, peers: [mac]).canOpen, isFalse);
  });

  test('malformed stored state is neither a target nor a reset to local',
      () async {
    final calls = <String>[];
    messenger.setMockMethodCallHandler(mozeFrontendChannel, (call) async {
      calls.add(call.method);
      return true;
    });
    for (final record in [
      false,
      {},
      {...computer.toMap(), 'mode': 'first'},
      {...computer.toMap(), 'version': 1.0},
      {...computer.toMap(), 'version': 2},
      {...computer.toMap(), 'peerId': 23},
      {...computer.toMap(), 'token': 'dummy'},
      for (final id in [
        '',
        'foo\n',
        ' mac-A',
        'mac:A',
        'foo/bar',
        '..',
        'x' * 81
      ])
        {...computer.toMap(), 'peerId': id}
    ]) {
      final parsed = PrimaryCore.fromMap(record);
      expect(parsed.valid, isFalse);
      expect(parsed.hasPreference, isFalse);
      expect(parsed.toMap, throwsStateError);
      expect(await parsed.save(), isFalse);
      for (final desktop in [true, false]) {
        final route = parsed.resolve(isMac: desktop, peers: [mac, reverse]);
        expect(route.canOpen, isFalse);
        expect(route.peerId, isNull);
        expect(route.requiresProbe, isFalse);
      }
    }
    expect(PrimaryCore.validPeerId('m' * 80), isTrue);
    expect(await const PrimaryCore(peerId: '/unsafe').save(), isFalse);
    expect(calls, isEmpty);
  });

  test('exact pinned id, never a label, discovery hint or another paired Mac',
      () {
    for (final peers in <List<Map>>[
      [],
      [
        {...mac, 'id': 'mac-B', 'label': 'mac-A'}
      ],
      [
        {...mac, 'id': 'mac-a'}
      ],
      [mac, mac],
      [
        mac,
        {...mac, 'state': 'revoked'}
      ],
      [
        {...mac, 'revoked': true}
      ],
      [
        {...mac, 'paired': false}
      ],
    ]) {
      final route = computer.resolve(isMac: false, peers: peers);
      expect(route.isRemote, isTrue);
      expect(route.peerId, 'mac-A');
      expect(route.health, PrimaryHealth.unpaired);
      expect(route.canOpen, isFalse);
      expect(route.requiresProbe, isFalse);
    }
    final other = {...mac, 'id': 'mac-B'};
    final offline = computer.resolve(isMac: false, peers: [
      other,
      {...mac, 'state': 'offline'}
    ]);
    expect(offline.peerId, 'mac-A');
    expect(offline.requiresProbe, isTrue);
    expect(offline.canOpen, isFalse);
    final ready = computer.resolve(isMac: false, peers: [other, mac]);
    expect(ready.canOpen, isTrue);
    expect(ready.peerId, 'mac-A');
    expect(ready.requiresProbe, isFalse);
  });

  test(
      'revocation and wrong protocol win over reconnect; success needs a fresh probe',
      () {
    for (final state in ['expired', 'revoked', 'unpaired', 'disconnected']) {
      expect(
          computer
              .resolve(
                  isMac: false,
                  peers: [
                    {...mac, 'state': state}
                  ],
                  reconnecting: true)
              .health,
          PrimaryHealth.unpaired);
    }
    for (final state in ['unsupported', 'versionMismatch', 'incompatible']) {
      expect(
          computer
              .resolve(
                  isMac: false,
                  peers: [
                    {...mac, 'state': state}
                  ],
                  reconnecting: true)
              .health,
          PrimaryHealth.incompatible);
    }
    expect(
        computer.resolve(isMac: false, peers: [mac], reconnecting: true).health,
        PrimaryHealth.reconnecting);
    for (final row in [
      {'id': 'mac-A', 'mode': 'mac', 'connected': true},
      {'id': 'mac-A', 'online': true},
      {'id': 'mac-A', 'state': 'connected'},
      {...mac, 'online': false},
      {...mac, 'state': 'unknown'},
    ]) {
      expect(computer.resolve(isMac: false, peers: [row]).health,
          PrimaryHealth.offline);
    }
    expect(computer.resolve(isMac: false, peers: [mac]).health,
        PrimaryHealth.connected);
    expect(computer.resolve(isMac: false, peers: []).health,
        PrimaryHealth.unpaired);
  });

  test(
      'a snapshot, incoming stream, or unrelated capability is never a reverse mount',
      () {
    for (final row in [
      {'id': 'phone_1', 'name': 'Phone', 'connected': true},
      {'id': 'phone_1', 'v': 1, 'snapshot': {}, 'state': 'connected'},
      {'id': 'phone_1', 'state': 'connected', 'online': true},
      {...reverse, 'reverseAuthorized': false},
      {
        ...reverse,
        'capabilities': ['clipboard.write']
      },
      {...reverse, 'capabilities': 'workspace.read'},
      {...reverse, 'online': false},
      {...reverse, 'connected': false},
      {...reverse, 'state': 'offline'},
      Map.of(reverse)..remove('protocol'),
    ]) {
      expect(phone.resolve(isMac: true, peers: [row]).health,
          PrimaryHealth.offline);
    }
    for (final wrong in ['1', 2, 1.0, null]) {
      final route = phone.resolve(isMac: true, peers: [
        {...reverse, 'protocol': wrong}
      ]);
      expect(route.health, PrimaryHealth.incompatible);
      expect(route.canOpen, isFalse);
    }
    // Synthetic verified handshake, not an end-to-end phone connection.
    expect(phone.resolve(isMac: true, peers: [reverse]).canOpen, isTrue);
    expect(
        phone
            .resolve(isMac: true, peers: [reverse], reconnecting: true)
            .canOpen,
        isFalse);
    expect(
        phone.resolve(isMac: true, peers: [
          {...reverse, 'state': 'revoked'}
        ]).canOpen,
        isFalse);
  });

  test(
      'bridge errors and false, null or nonboolean writes do not report success',
      () async {
    expect((await PrimaryCore.load()).valid, isFalse);
    expect(await computer.save(), isFalse);
    messenger.setMockMethodCallHandler(mozeFrontendChannel,
        (_) async => throw PlatformException(code: 'storage_failed'));
    final unavailable = await PrimaryCore.load();
    expect(unavailable.valid, isFalse);
    expect(unavailable.resolve(isMac: false, peers: [mac]).canOpen, isFalse);
    expect(await computer.save(), isFalse);
    for (final result in [
      false,
      null,
      1,
      'true',
      {'ok': true}
    ]) {
      messenger.setMockMethodCallHandler(
          mozeFrontendChannel, (_) async => result);
      expect(await computer.save(), isFalse);
    }
  });

  testWidgets(
      'late bridge completions do not retry or silently switch a workspace',
      (tester) async {
    final calls = <String>[];
    final responses = <Completer<Object?>>[];
    messenger.setMockMethodCallHandler(mozeFrontendChannel, (call) {
      calls.add(call.method);
      final result = Completer<Object?>();
      responses.add(result);
      return result.future;
    });
    final reading = PrimaryCore.load();
    await tester.pump(const Duration(seconds: 6));
    expect((await reading).valid, isFalse);
    final saving = computer.save();
    await tester.pump(const Duration(seconds: 6));
    expect(await saving, isFalse);
    responses.first.complete(computer.toMap());
    responses.last.complete(true);
    await tester.pump();
    expect(calls, ['getPrimaryCore', 'setPrimaryCore']);
    expect(tester.takeException(), isNull);
  });
}
