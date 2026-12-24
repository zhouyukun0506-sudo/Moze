import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/connection_preflight.dart';
import 'package:openmausbot_flutter/devices_add_page.dart';
import 'package:openmausbot_flutter/widgets/moze_connection_preflight.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const frontend = MethodChannel('com.openmausbot.android/frontend');
  final now = DateTime.utc(2026, 12, 18, 12);

  Map<String, Object?> preflightMap() => {
        'checkedAt': now.millisecondsSinceEpoch,
        'durationMs': 63,
        'steps': [
          {
            'phase': 'host',
            'state': 'confirmed',
            'code': 'reachable',
            'durationMs': 12
          },
          {
            'phase': 'identity',
            'state': 'confirmed',
            'code': 'certificate_pinned',
            'durationMs': 8
          },
          {
            'phase': 'pairing',
            'state': 'confirmed',
            'code': 'pairing_valid',
            'durationMs': 20
          },
          {
            'phase': 'capabilities',
            'state': 'confirmed',
            'code': 'capabilities_partial',
            'durationMs': 23
          },
        ],
        'capabilities': {
          'workspace': {'grant': 'allowed', 'available': 'available'},
          'files': {'grant': 'allowed', 'available': 'unverified'},
          'desktop': {
            'grant': 'allowed',
            'available': 'unavailable',
            'reason': 'screen_recording_missing'
          },
        },
        'address': 'https://192.168.77.88:19010',
        'token': 'omb_pair_secret',
        'fingerprint': 'f' * 64,
      };

  tearDown(() {
    messenger.setMockMethodCallHandler(frontend, null);
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
  });

  testWidgets('preflight sheet shows stages and capabilities and copies only on tap',
      (tester) async {
    final clipboard = <String?>[];
    messenger.setMockMethodCallHandler(SystemChannels.platform,
        (call) async {
      if (call.method == 'Clipboard.setData') {
        clipboard.add((call.arguments as Map)['text'] as String?);
      }
      return null;
    });
    final report = MozeConnectionPreflight.fromBridge(preflightMap());
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => FilledButton(
            key: const ValueKey('open-sheet'),
            onPressed: () => showMozeConnectionPreflight(context,
                preflight: report),
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.byKey(const ValueKey('open-sheet')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('connection-preflight-sheet')),
        findsOneWidget);
    expect(find.textContaining('macOS Screen Recording is missing'),
        findsOneWidget);
    expect(find.byKey(const ValueKey('preflight-cap-files')), findsOneWidget);
    expect(find.text('Allowed · not yet verified'), findsOneWidget);
    expect(find.textContaining('192.168.77.88'), findsNothing);
    expect(find.textContaining('omb_pair_secret'), findsNothing);
    expect(find.textContaining('ffffffff'), findsNothing);
    expect(clipboard, isEmpty);

    await tester.tap(find.byKey(const ValueKey('connection-diagnostics-copy')));
    await tester.pumpAndSettle();
    expect(clipboard, hasLength(1));
    expect(clipboard.single, contains('Desktop: Temporarily unavailable'));
    expect(clipboard.single, isNot(contains('192.168.77.88')));
    expect(clipboard.single, isNot(contains('omb_pair_secret')));
    expect(clipboard.single, isNot(contains('ffffffff')));
  });

  testWidgets('device page checks a paired computer and shows structured result',
      (tester) async {
    final computer = <String, Object?>{
      'id': 'mac-synthetic-1',
      'label': 'Synthetic Studio',
      'address': 'http://192.168.0.20:19010',
      'state': 'connected',
      'online': true,
      'tls': true,
    };
    messenger.setMockMethodCallHandler(frontend, (call) async {
      switch (call.method) {
        case 'getPairingOffers':
          return {'host': '', 'offers': <Object?>[]};
        case 'getPhoneAccessState':
          return {'supported': false, 'enabled': false};
        case 'getComputerConnections':
          return [computer];
        case 'getDiscoveredComputers':
          return <Object?>[];
        case 'getRemoteControlState':
          return {'supported': true};
        case 'checkComputerConnection':
          expect((call.arguments as Map)['id'], 'mac-synthetic-1');
          return preflightMap();
        default:
          return null;
      }
    });
    await tester.binding.setSurfaceSize(const Size(390, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(const MaterialApp(home: DeviceAddPage()));
    await tester.pumpAndSettle();
    final check = find.byKey(const ValueKey('check-connection-mac-synthetic-1'));
    await tester.scrollUntilVisible(check, 250,
        scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    await tester.tap(check);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('connection-preflight-sheet')),
        findsOneWidget);
    expect(find.textContaining('TLS identity'), findsWidgets);
    expect(find.byKey(const ValueKey('preflight-cap-workspace')),
        findsOneWidget);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('connection-preflight-sheet')),
        findsNothing);
  });

  testWidgets('pairing failure keeps the page and offers the classified next step',
      (tester) async {
    messenger.setMockMethodCallHandler(frontend, (call) async {
      switch (call.method) {
        case 'getPairingOffers':
          return {'host': '', 'offers': <Object?>[]};
        case 'getPhoneAccessState':
          return {'supported': false, 'enabled': false};
        case 'getComputerConnections':
          return <Object?>[];
        case 'getDiscoveredComputers':
          return <Object?>[];
        case 'scanPairingQr':
          throw PlatformException(
              code: 'pairing_code_expired',
              message: 'raw server detail that must not drive the UI');
        default:
          return null;
      }
    });
    await tester.binding.setSurfaceSize(const Size(390, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(const MaterialApp(home: DeviceAddPage()));
    await tester.pumpAndSettle();
    final scan = find.byKey(const ValueKey('scan-computer-pairing-qr'));
    await tester.scrollUntilVisible(scan, 200,
        scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    await tester.tap(scan);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('pairing-next-action')), findsOneWidget);
    final status = tester.widget<Text>(
        find.byKey(const ValueKey('computer-connection-status')));
    expect(status.data, contains('expired'));
    expect(status.data, isNot(contains('raw server detail')));
    expect(find.byKey(const ValueKey('scan-computer-pairing-qr')),
        findsOneWidget);
    expect(find.text('Try QR again'), findsOneWidget);
  });

  testWidgets('runMozeConnectionCheck invokes read-only recovery only when target stays current',
      (tester) async {
    var recovered = 0;
    var stillCurrent = true;
    messenger.setMockMethodCallHandler(frontend, (call) async {
      if (call.method == 'checkComputerConnection') return preflightMap();
      return null;
    });
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => FilledButton(
            key: const ValueKey('run-check'),
            onPressed: () => runMozeConnectionCheck(
              context,
              deviceId: 'mac-synthetic-1',
              isStillCurrent: () => stillCurrent,
              onRecovered: () async {
                recovered++;
              },
            ),
            child: const Text('check'),
          ),
        ),
      ),
    ));
    await tester.tap(find.byKey(const ValueKey('run-check')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('connection-preflight-sheet')), findsOneWidget);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    expect(recovered, 1);

    // Switching target before closing discards the stale recovery callback.
    await tester.tap(find.byKey(const ValueKey('run-check')));
    await tester.pumpAndSettle();
    stillCurrent = false;
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    expect(recovered, 1);
  });

  testWidgets('certificate changed badge is shown and Mac TLS notice requires re-pair confirmation',
      (tester) async {
    var reverified = 0;
    messenger.setMockMethodCallHandler(frontend, (call) async {
      switch (call.method) {
        case 'getPairingOffers':
          return {
            'host': '192.168.1.10:19010',
            'offers': [
              {
                'id': 'offer-1',
                'code': '123456',
                'expiresAt': now.millisecondsSinceEpoch + 120000,
                'remainingMs': 95000,
                'pairingRef': '00000000-0000-4000-8000-000000000099',
              }
            ],
          };
        case 'getPhoneAccessState':
          return {'supported': false, 'enabled': false};
        case 'getComputerConnections':
          return [
            {
              'id': 'mac-cert-1',
              'label': 'Synthetic Studio',
              'state': 'certificate_changed',
              'online': false,
              'tls': true,
            }
          ];
        case 'getDiscoveredComputers':
          return <Object?>[];
        case 'reverifyCompanionTls':
          reverified++;
          return {'supported': false, 'enabled': false};
        default:
          return null;
      }
    });
    await tester.binding.setSurfaceSize(const Size(390, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(const MaterialApp(home: DeviceAddPage()));
    await tester.pumpAndSettle();
    expect(find.textContaining('Certificate changed'), findsOneWidget);
    final rem = find.byKey(const ValueKey('offer-remaining-offer-1'));
    await tester.scrollUntilVisible(rem, 250,
        scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    expect(rem, findsOneWidget);
    expect(find.textContaining('Remaining 1:35'), findsOneWidget);
    expect(reverified, 0);
  });
}
