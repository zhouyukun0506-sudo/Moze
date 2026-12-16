import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/devices_add_page.dart';
import 'package:openmausbot_flutter/widgets/phone_relay_page.dart';
import 'package:openmausbot_flutter/widgets/paired_phone_panel.dart';

const _channel = MethodChannel('com.openmausbot.android/frontend');

class _PeerFixture {
  var enabled = true;
  var unreadable = false;
  var failDelete = false;
  var failRead = false;
  var android = false;
  var local = true;
  var polls = 0;
  var generated = 0;
  final calls = <MethodCall>[];
  int changes = 0;
  String? ref;
  String? name;
  String? reported;
  bool confirmed = false;
  Completer<Object?>? slow;
  Map<String, Object?> get state => {
        'supported': true,
        'enabled': enabled,
        'ready': enabled,
        'tls': true,
        'devicesUnreadable': unreadable,
        'pairedPhones': [
          if (name != null)
            {
              'id': 'phone-1',
              'name': name,
              'modelName': 'PKC110',
              'lastSeenAt': 1780000000000,
              'connected': confirmed,
              'pending': !confirmed,
            },
        ],
        'pairingProgress': {
          'openRef': ref,
          'receipt': reported == null
              ? null
              : {
                  'ref': reported,
                  'id': 'phone-1',
                  'confirmed': confirmed,
                },
        },
      };
  Future<Object?> handle(MethodCall call) async {
    calls.add(call);
    switch (call.method) {
      case 'getPairingOffers':
        return {
          'offers': <Object?>[
            if (ref != null) {'id': 'open', 'code': '012345', 'pairingRef': ref}
          ]
        };
      case 'getComputerConnections':
        return [
          for (final id in ['mac-A', 'mac-unsafe'])
            {
              'id': id,
              'deviceId': 'phone-A',
              'label': id,
              'state': 'connected',
              'online': true,
              'tls': id == 'mac-A',
              'pairedAt': 1234
            }
        ];
      case 'getActiveWorkspace':
        return {
          'mode': local ? 'local' : 'mac',
          'id': local ? null : 'mac-A',
          'workspaceEpoch': 1
        };
      case 'pollPhoneRelay':
        return {'v': 1, 'deviceId': 'phone-A', 'request': null};
      case 'closePhoneRelay':
        return true;
      case 'getPhoneAccessState':
        if (android) return {'supported': false, 'enabled': false};
        if ((call.arguments as Map?)?['pairingOnly'] == true) {
          polls++;
          if (slow != null) return slow!.future;
        }
        if (failRead) {
          throw PlatformException(code: 'offline', message: 'Offline');
        }
        return state;
      case 'createPairingOffer':
        ref = 'ref-${++generated}';
        return {
          'id': 'offer-$generated',
          'code': '012345',
          'pairingRef': ref,
          'expiresAt': DateTime.now().millisecondsSinceEpoch + 120000
        };
      case 'cancelPairingOffer':
        ref = null;
        return null;
      case 'renamePairedPhone':
        name = (call.arguments as Map)['name'] as String;
        return {'id': 'phone-1', 'ok': true};
      case 'revokePairedPhone':
        if (failDelete) return {'id': 'phone-other', 'ok': true};
        name = null;
        return {'id': 'phone-1', 'ok': true};
    }
    return null;
  }
}

Future<void> _mount(WidgetTester tester, _PeerFixture peer) async {
  tester.view.physicalSize = const Size(1080, 1450);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  tester.binding.defaultBinaryMessenger
      .setMockMethodCallHandler(_channel, peer.handle);
  addTearDown(() => tester.binding.defaultBinaryMessenger
      .setMockMethodCallHandler(_channel, null));
  await tester.pumpWidget(
      MaterialApp(home: DeviceAddPage(onPhoneRegistryChanged: () async {
    peer.changes++;
  })));
  await tester.pumpAndSettle();
}

Future<void> _start(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('create-pairing-offer')));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

Future<void> _tick(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 1100));
  await tester.pump();
}

void main() {
  final mac = TargetPlatformVariant.only(TargetPlatform.macOS);
  testWidgets(
      'QR stays pending until the returned device uses the credential, confirms once, and stops polling',
      (tester) async {
    final peer = _PeerFixture();
    await _mount(tester, peer);
    await _start(tester);
    expect(find.text('012345'), findsOneWidget);
    peer.reported = peer.ref;
    peer.ref = null;
    peer.name = 'PKC110';
    await _tick(tester);
    expect(find.text('012345'), findsNothing);
    expect(find.text('Phone paired successfully'), findsNothing);
    expect(find.text('PKC110'), findsOneWidget);
    peer.confirmed = true;
    await _tick(tester);
    expect(find.text('Phone paired successfully'), findsOneWidget);
    expect(find.textContaining('Last active'), findsOneWidget);
    expect(find.byKey(const ValueKey('paired-phone-phone-1')), findsOneWidget);
    final count = peer.polls;
    await _tick(tester);
    expect(peer.polls, count);
  }, variant: mac);

  testWidgets(
      'different receipts, stale non-QR rows, closed windows do not imply success',
      (tester) async {
    final peer = _PeerFixture()
      ..name = 'Old phone'
      ..confirmed = true
      ..reported = 'old-ref';
    await _mount(tester, peer);
    await _start(tester);
    await _tick(tester);
    expect(find.text('012345'), findsOneWidget);
    expect(find.text('Phone paired successfully'), findsNothing);
    peer.ref = null;
    await _tick(tester);
    expect(find.text('012345'), findsNothing);
    expect(find.text('Phone paired successfully'), findsNothing);
    final count = peer.polls;
    await _tick(tester);
    expect(peer.polls, count);
  }, variant: mac);

  testWidgets(
      'cancel and disposal invalidate in-flight status including a late success',
      (tester) async {
    final peer = _PeerFixture();
    await _mount(tester, peer);
    await _start(tester);
    final reply = Completer<Object?>();
    peer.slow = reply;
    await _tick(tester);
    await _tick(tester);
    expect(peer.polls, 1);
    await tester.tap(find.byTooltip('Cancel code'));
    await tester.pump();
    peer.reported = 'ref-1';
    peer.name = 'Late';
    peer.confirmed = true;
    reply.complete(peer.state);
    await _tick(tester);
    expect(find.text('Phone paired successfully'), findsNothing);
    expect(peer.polls, 1);
    peer.slow = null;
    await _start(tester);
    await tester.pumpWidget(const SizedBox());
    final count = peer.polls;
    await _tick(tester);
    expect(peer.polls, count);
    expect(tester.takeException(), isNull);
  }, variant: mac);

  testWidgets(
      'rename preserves model; cancel and wrong-id replies never revoke another phone',
      (tester) async {
    final peer = _PeerFixture()
      ..name = 'PKC110'
      ..confirmed = true;
    await _mount(tester, peer);
    await tester.tap(find.byKey(const ValueKey('rename-phone-phone-1')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'School phone');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.text('School phone'), findsOneWidget);
    expect(find.textContaining('PKC110'), findsOneWidget);
    Future<void> revoke(String action) async {
      await tester.tap(find.byKey(const ValueKey('revoke-phone-phone-1')));
      await tester.pumpAndSettle();
      await tester.tap(find.text(action));
      await tester.pumpAndSettle();
    }

    await revoke('Cancel');
    expect(peer.calls.where((c) => c.method == 'revokePairedPhone'), isEmpty);
    peer.failDelete = true;
    await revoke('Revoke');
    expect(find.text('School phone'), findsOneWidget);
    peer.failDelete = false;
    await revoke('Revoke');
    expect(
        peer.calls.lastWhere((c) => c.method == 'revokePairedPhone').arguments,
        {'id': 'phone-1'});
    expect(find.text('School phone'), findsNothing);
    expect(find.text('No paired phones'), findsOneWidget);
  }, variant: mac);

  testWidgets(
      'unreadable device store does not appear empty, blocks pairing and supports explicit recovery',
      (tester) async {
    final peer = _PeerFixture()..unreadable = true;
    await _mount(tester, peer);
    expect(find.text('No paired phones'), findsNothing);
    expect(find.text('Paired phones unavailable'), findsOneWidget);
    expect(
        tester
            .widget<FilledButton>(
                find.byKey(const ValueKey('create-pairing-offer')))
            .onPressed,
        isNull);
    peer.unreadable = false;
    await tester.tap(find.byKey(const ValueKey('refresh-phones')));
    await tester.pumpAndSettle();
    expect(find.text('No paired phones'), findsOneWidget);
  }, variant: mac);

  testWidgets(
      'reopen a QR, recover a temporary status failure and refresh parent once',
      (tester) async {
    final fixture = _PeerFixture()..ref = 'existing';
    await _mount(tester, fixture);
    expect(find.text('Phone access is on'), findsOneWidget);
    expect(find.text('012345'), findsOneWidget);
    fixture.failRead = true;
    await _tick(tester);
    expect(find.text('Phone paired successfully'), findsNothing);
    expect(find.text('Paired phones unavailable'), findsOneWidget);
    fixture.failRead = false;
    fixture.reported = fixture.ref;
    fixture.ref = null;
    fixture.confirmed = true;
    fixture.name = 'PKC110';
    await _tick(tester);
    expect(find.text('Phone paired successfully'), findsOneWidget);
    expect(find.text('PKC110'), findsOneWidget);
    expect(fixture.changes, 1);
  }, variant: mac);

  testWidgets(
      'Android collaboration opens for the pinned Mac only from the local phone workspace',
      (tester) async {
    final fixture = _PeerFixture()
      ..android = true
      ..local = false;
    await _mount(tester, fixture);
    final grant = find.byKey(const ValueKey('phone-collaboration-mac-A'));
    expect(grant, findsOneWidget);
    expect(find.byKey(const ValueKey('phone-collaboration-mac-unsafe')),
        findsNothing);
    await tester.ensureVisible(grant);
    await tester.tap(grant);
    await tester.pumpAndSettle();
    expect(find.byType(PhoneRelayPage), findsNothing);
    fixture.local = true;
    await tester.tap(grant);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 550));
    expect(find.byType(PhoneRelayPage), findsOneWidget);
    final page = tester.widget<PhoneRelayPage>(find.byType(PhoneRelayPage));
    expect(page.computer['id'], 'mac-A');
    expect(
        fixture.calls.where((c) => c.method == 'executePhoneRelay'), isEmpty);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets(
      'compact phone panel wraps long names, date and controls at 320dp and 200%',
      (tester) async {
    tester.view.physicalSize = const Size(320, 1240);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final fixture = _PeerFixture()
      ..name = 'School phone · 📱实验测试 #12 机器 A'
      ..confirmed = true;
    final rows = PairedPhone.read(fixture.state);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: MediaQuery(
                data: const MediaQueryData(textScaler: TextScaler.linear(2)),
                child: SingleChildScrollView(
                    child: PairedPhonePanel(
                        phones: rows,
                        busy: false,
                        onRefresh: () {},
                        onChange: (_, __) {}))))));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('rename-phone-phone-1')), findsOneWidget);
    expect(tester.takeException(), isNull);
  }, variant: mac);
}
