import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/devices_add_page.dart';
import 'package:openmausbot_flutter/main.dart' as moze_main;

void main() {
  const channel = MethodChannel('com.openmausbot.android/frontend');

  Future<void> pumpPage(
      WidgetTester tester, Future<Object?> Function(MethodCall) handler) async {
    tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, handler);
    await tester.pumpWidget(const MaterialApp(home: DeviceAddPage()));
    await tester.pumpAndSettle();
  }

  tearDown(() {
    TestWidgetsFlutterBinding.ensureInitialized()
        .defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  testWidgets('Mac QR controls stay visible when status bridge is unavailable',
      (tester) async {
    await pumpPage(tester, (call) async {
      if (call.method == 'getPhoneAccessState') {
        throw PlatformException(code: 'bridge_unavailable', message: 'offline');
      }
      return switch (call.method) {
        'getPairingOffers' => {'host': '', 'offers': []},
        'getRemoteControlState' => {'supported': false},
        _ => null,
      };
    });
    expect(find.text('Allow phone control'), findsOneWidget);
    expect(find.text('offline'), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets(
      'computer connection submits the official six digit companion code',
      (tester) async {
    MethodCall? pairingCall;
    final connectedRows = <Object?>[];
    await pumpPage(tester, (call) async {
      if (call.method == 'getRemoteControlState') {
        return {'supported': true, 'installed': false};
      }
      if (call.method == 'getPhoneAccessState')
        return {'supported': false, 'enabled': false};
      if (call.method == 'getComputerConnections') return connectedRows;
      if (call.method == 'getPairingOffers') return {'host': '', 'offers': []};
      if (call.method == 'connectComputer') {
        pairingCall = call;
        final row = {
          'id': 'fixture-device',
          'label': 'Fixture Mac',
          'state': 'connected',
          'online': true,
        };
        connectedRows.add(row);
        return row;
      }
      return null;
    });

    await tester.enterText(find.byKey(const ValueKey('computer-address')),
        'https://fixture.local:8810');
    final pairing = find.byKey(const ValueKey('computer-pairing-code'));
    for (final bad in ['12345','12345x6','1234567']) {
      await tester.enterText(pairing,bad);
      await tester.tap(find.text('Connect and verify'));
      await tester.pumpAndSettle();
      expect(pairingCall,isNull);
      expect(tester.widget<TextField>(pairing).focusNode!.hasFocus,isTrue);
      expect(find.text('Enter exactly six digits'),findsOneWidget);
    }
    await tester.enterText(pairing,'12 34 56');
    await tester.tap(find.text('Connect and verify'));
    await tester.pumpAndSettle();

    expect(pairingCall?.arguments, {
      'address': 'https://fixture.local:8810',
      'code': '123456',
    });
    expect(
        find.text('Computer connected. Pairing was verified.'), findsOneWidget);
    expect(find.text('Fixture Mac'), findsOneWidget);
  });

  testWidgets('assistant access follows one explicit target and can be revoked',
      (tester) async {
    final grants = <Object?>[];
    final writes = <Map<Object?, Object?>>[];
    final connections = <Map<String, Object?>>[
      for (final id in ['A', 'B'])
        {
          'id': id,
          'label': id,
          'pairedAt': 10,
          'state': 'connected',
          'online': true,
          'tls': true,
          'revoked': false,
          'paired': true,
          'assistantEnabled': false,
        },
    ];
    await pumpPage(tester, (call) async {
      if (call.method == 'setAssistantMac') {
        final args = Map<Object?, Object?>.from(call.arguments as Map);
        writes.add(args);
        grants.add(args['id']);
        for (final row in connections) {
          row['assistantEnabled'] = args['id'] == row['id'];
        }
        return null;
      }
      return switch (call.method) {
        'getActiveWorkspace' => {'mode': 'local', 'workspaceEpoch': 7},
        'getRemoteControlState' => {'supported': true, 'installed': false},
        'getPhoneAccessState' => {'supported': false, 'enabled': false},
        'getPairingOffers' => {'host': '', 'offers': []},
        'getComputerConnections' => connections,
        _ => null,
      };
    });
    Finder toggle(String id) => find.byKey(ValueKey('assistant-mac-$id'));
    Future<void> flip(String id) async {
      await tester.ensureVisible(toggle(id));
      await tester.pumpAndSettle();
      await tester.tap(toggle(id));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('compute-confirm')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('compute-confirm')));
      await tester.pumpAndSettle();
    }

    expect(grants, isEmpty);
    await flip('A');
    expect(tester.widget<SwitchListTile>(toggle('A')).value, isTrue);
    await flip('B');
    expect(tester.widget<SwitchListTile>(toggle('A')).value, isFalse);
    expect(tester.widget<SwitchListTile>(toggle('B')).value, isTrue);
    await flip('B');
    expect(tester.widget<SwitchListTile>(toggle('A')).value, isFalse);
    expect(tester.widget<SwitchListTile>(toggle('B')).value, isFalse);
    expect(grants, ['A', 'B', null]);
    expect(writes, [
      {'id': 'A', 'guarded': true, 'expectedMacId': null, 'workspaceEpoch': 7},
      {'id': 'B', 'guarded': true, 'expectedMacId': 'A', 'workspaceEpoch': 7},
      {'id': null, 'guarded': true, 'expectedMacId': 'B', 'workspaceEpoch': 7},
    ]);
  });

  testWidgets('scan flow redeems only the scanned official Companion URI',
      (tester) async {
    const link =
        'openmausbot://pair?address=192.168.0.63%3A19010&token=omb_pair_AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA&code=004209&name=Moze%20Mac';
    MethodCall? redeemCall;
    final connectedRows = <Object?>[];
    await pumpPage(tester, (call) async {
      return switch (call.method) {
        'getPairingOffers' => {'host': '', 'offers': []},
        'getRemoteControlState' => {'supported': true, 'installed': false},
        'getPhoneAccessState' => {'supported': false, 'enabled': false},
        'getComputerConnections' => connectedRows,
        'scanPairingQr' => link,
        'connectComputerQr' => () {
            redeemCall = call;
            final row = {
              'id': 'qr-device',
              'label': 'Moze Mac',
              'state': 'connected',
              'online': true,
            };
            connectedRows.add(row);
            return row;
          }(),
        _ => null,
      };
    });
    await tester.tap(find.byKey(const ValueKey('scan-computer-pairing-qr')));
    await tester.pumpAndSettle();
    expect(redeemCall?.arguments, {'link': link});
    expect(find.text('Moze Mac'), findsOneWidget);
    expect(find.textContaining('trusted local network'), findsOneWidget);
  });

  testWidgets('Mac pairing offers render a QR and remain cancellable',
      (tester) async {
    var active = false;
    const png = <int>[
      137,
      80,
      78,
      71,
      13,
      10,
      26,
      10,
      0,
      0,
      0,
      13,
      73,
      72,
      68,
      82,
      0,
      0,
      0,
      1,
      0,
      0,
      0,
      1,
      8,
      6,
      0,
      0,
      0,
      31,
      21,
      196,
      137,
      0,
      0,
      0,
      11,
      73,
      68,
      65,
      84,
      120,
      156,
      99,
      96,
      0,
      2,
      0,
      0,
      5,
      0,
      1,
      167,
      88,
      114,
      160,
      0,
      0,
      0,
      0,
      73,
      69,
      78,
      68,
      174,
      66,
      96,
      130,
    ];
    await pumpPage(tester, (call) async {
      return switch (call.method) {
        'getPairingOffers' => {
            'host': '192.168.0.63:19010',
            'offers': active
                ? [
                    {
                      'id': 'mac-offer',
                      'code': '004209',
                      'expiresAt': 1796539999000,
                      'qr': Uint8List.fromList(png),
                    },
                  ]
                : <Object?>[],
          },
        'getRemoteControlState' => {'supported': false},
        'getPhoneAccessState' => {
            'supported': true,
            'enabled': true,
            'ready': true,
            'address': '192.168.0.63:19010',
            'endToEndEncrypted': false,
          },
        'getComputerConnections' => <Object?>[],
        'createPairingOffer' => () {
            active = true;
            return {
              'id': 'mac-offer',
              'code': '004209',
              'expiresAt': 1796539999000,
              'qr': Uint8List.fromList(png),
            };
          }(),
        'cancelPairingOffer' => () {
            active = false;
            return null;
          }(),
        _ => null,
      };
    });
    await tester.drag(find.byType(ListView).first, const Offset(0, -600));
    await tester.pumpAndSettle();
    expect(find.text('Show pairing QR'), findsOneWidget);
    await tester.tap(find.text('Show pairing QR'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('mac-pairing-qr')), findsOneWidget);
    expect(find.text('004209'), findsOneWidget);
    await tester.ensureVisible(find.byTooltip('Cancel code'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Cancel code'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('mac-pairing-qr')), findsNothing);
  });

  testWidgets(
      'device settings presents Connect computer before local phone pairing',
      (tester) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel,
        (call) async {
      if (call.method == 'getDeviceSnapshot') {
        return {
          'platform': 'Android',
          'deviceName': 'Fixture phone',
          'sessions': <Object?>[],
          'ports': <String, Object?>{},
          'engines': <Object?>[],
        };
      }
      if (call.method == 'getPhoneAccessState') return {'supported': false};
      if (call.method == 'getRemoteControlState')
        return {'supported': true, 'installed': false};
      if (call.method == 'getComputerConnections') return <Object?>[];
      if (call.method == 'getPairingOffers') return {'host': '', 'offers': []};
      return null;
    });
    await tester.pumpWidget(MaterialApp(
      home: moze_main.DeviceSettingsPage(
        onOpenNativeRoute: (_) {},
        onOpenProvider: (_) {},
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Connect computer'), findsOneWidget);
    await tester.tap(find.byTooltip('Connect computer'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('computer-address')), findsOneWidget);
    await tester.drag(find.byType(ListView).first, const Offset(0, -700));
    await tester.pumpAndSettle();
    expect(find.text('A one-time code'), findsOneWidget);
    expect(find.text('Create pairing code'), findsOneWidget);
  });

  testWidgets(
      'nearby discovered Macs render with TLS badge and pair with fingerprint',
      (tester) async {
    MethodCall? pairCall;
    final connectedRows = <Object?>[];
    await pumpPage(tester, (call) async {
      return switch (call.method) {
        'getPairingOffers' => {'host': '', 'offers': []},
        'getRemoteControlState' => {'supported': true, 'installed': false},
        'getPhoneAccessState' => {'supported': false, 'enabled': false},
        'getComputerConnections' => connectedRows,
        'getDiscoveredComputers' => [
            {
              'name': 'Studio Mac',
              'host': 'studio-mac.local',
              'ip': '192.168.1.43',
              'port': 19010,
              'tls': true,
              'fp': 'a' * 64,
              'address': 'https://192.168.1.43:19010',
            }
          ],
        'connectComputer' => () {
            pairCall = call;
            final row = {
              'id': 'mac-1',
              'label': 'Studio Mac',
              'state': 'connected',
              'online': true,
              'tls': true,
            };
            connectedRows.add(row);
            return row;
          }(),
        _ => null,
      };
    });

    await tester.ensureVisible(find.text('Studio Mac'));
    await tester.pumpAndSettle();
    expect(find.textContaining('https://192.168.1.43:19010'), findsOneWidget);
    await tester.tap(find.text('Pair'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      ),
      '65 43 21',
    );
    await tester.tap(find.descendant(
      of: find.byType(AlertDialog),
      matching: find.text('Pair'),
    ));
    await tester.pumpAndSettle();

    expect(pairCall?.arguments, {
      'address': 'https://192.168.1.43:19010',
      'code': '654321',
      'fingerprint': 'a' * 64,
    });
    await tester.ensureVisible(find.text('Workspace'));
    expect(find.text('Workspace'), findsOneWidget);
  });
}
