import 'dart:async';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmausbot_flutter/workspace_scope.dart';

const channel = MethodChannel('com.openmausbot.android/frontend');
const local = {'mode': 'local', 'workspaceEpoch': 0};
const mac = {'mode': 'mac', 'id': 'macA', 'workspaceEpoch': 2};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Object owner;
  setUp(() => owner = WorkspaceScope.acquire());
  tearDown(() {
    WorkspaceScope.release(owner);
    messenger.setMockMethodCallHandler(channel, null);
  });

  test('malformed/transition identities are not treated as a local device', () {
    for (final state in [
      null,
      {},
      {'mode': 'mac'},
      {'mode': 'mac', 'id': ' '},
      {'mode': 'local', 'id': 'macA'},
      {'mode': 'mac', 'id': '../x'},
      {...local, 'workspaceSwitching': true},
      {...mac, 'workspaceEpoch': -1},
      {...local, 'workspaceEpoch': '3'},
    ]) {
      expect(WorkspaceScope.parse(state), isNull);
    }
    expect(WorkspaceScope.parse(local)!.scope, 'local');
    expect(WorkspaceScope.parse(mac)!.scope, 'mac:macA');
  });

  test('old owner cannot release or pin the replacement owner', () {
    final old = owner;
    final oldTicket = WorkspaceScope.parse(mac)!;
    owner = WorkspaceScope.acquire();
    final newTicket = WorkspaceScope.parse(local)!;
    WorkspaceScope.pin(owner, newTicket);
    WorkspaceScope.release(old);
    WorkspaceScope.pin(old, oldTicket);
    expect(newTicket.isCurrent, isTrue);
    expect(oldTicket.isCurrent, isFalse);
    expect(WorkspaceScope.accepts(WorkspaceScope.parse(local)), isTrue);
    expect(WorkspaceScope.accepts(WorkspaceScope.parse(mac)), isFalse);
  });

  test('ticket issued in A cannot survive a failed switch or A→B→A', () async {
    final original = WorkspaceScope.parse(local)!;
    final first = WorkspaceScope.beginSwitch();
    expect(original.isCurrent, isFalse);
    expect(await WorkspaceScope.capture(), isNull);
    WorkspaceScope.endSwitch(first);
    final inB = WorkspaceScope.parse(mac)!;
    final second = WorkspaceScope.beginSwitch();
    WorkspaceScope.endSwitch(first);
    expect(WorkspaceScope.switching, isTrue);
    WorkspaceScope.endSwitch(second);
    expect(original.isCurrent, isFalse);
    expect(inB.isCurrent, isFalse);
    expect(WorkspaceScope.parse(local)!.isCurrent, isTrue);
  });

  test('in-flight capture is discarded even if final device is the same',
      () async {
    final late = Completer<Object?>();
    messenger.setMockMethodCallHandler(channel, (_) => late.future);
    final capture = WorkspaceScope.capture();
    WorkspaceScope.endSwitch(WorkspaceScope.beginSwitch());
    late.complete(local);
    expect(await capture, isNull);
  });

  test(
      'different engine switches and revocation are detected by native epoch and identity',
      () async {
    Map<String, Object?> reply = mac;
    messenger.setMockMethodCallHandler(channel, (_) async => reply);
    final captured = (await WorkspaceScope.capture())!;
    WorkspaceScope.pin(owner, captured);
    expect(await captured.verify(), isTrue);
    reply = {...mac, 'workspaceEpoch': 6};
    expect(await captured.verify(), isFalse);
    reply = local;
    expect(await WorkspaceScope.capture(), isNull);
    reply = {...mac, 'id': 'macB'};
    expect(await captured.verify(), isFalse);
  });

  test('missing native reply or platform failure cannot authorize an operation',
      () async {
    messenger.setMockMethodCallHandler(channel, (_) async => null);
    expect(await WorkspaceScope.capture(), isNull);
    messenger.setMockMethodCallHandler(
        channel, (_) async => throw PlatformException(code: 'revoked'));
    expect(await WorkspaceScope.capture(), isNull);
  });
}
