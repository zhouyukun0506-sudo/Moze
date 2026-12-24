import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/devices_add_page.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.openmausbot.android/frontend');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
  });

  testWidgets(
      'devices page uses shared confirmation, guarded write and readback for assistant access',
      (tester) async {
    final connections = <Map<String, Object?>>[
      _mac('A'),
      _mac('B'),
    ];
    final writes = <Map<Object?, Object?>>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'getActiveWorkspace':
          return {'mode': 'local', 'workspaceEpoch': 7};
        case 'getPairingOffers':
          return {'host': '', 'offers': []};
        case 'getPhoneAccessState':
          return {'supported': false, 'enabled': false};
        case 'getRemoteControlState':
          return {'supported': true, 'installed': false};
        case 'getDiscoveredComputers':
          return <Object?>[];
        case 'getComputerConnections':
          return [for (final row in connections) {...row}];
        case 'setAssistantMac':
          final args = Map<Object?, Object?>.from(call.arguments as Map);
          writes.add(args);
          for (final row in connections) {
            row['assistantEnabled'] = args['id'] == row['id'];
          }
          return null;
      }
      return null;
    });
    await tester.pumpWidget(const MaterialApp(home: DeviceAddPage()));
    await tester.pumpAndSettle();
    final a = find.byKey(const ValueKey('assistant-mac-A'));
    final b = find.byKey(const ValueKey('assistant-mac-B'));
    await tester.ensureVisible(a);
    await tester.pumpAndSettle();

    // Cancel keeps the original state and writes nothing.
    await tester.tap(a);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('compute-confirm')), findsOneWidget);
    expect(find.textContaining('A · A'), findsWidgets);
    await tester.tap(find.byKey(const ValueKey('compute-cancel')));
    await tester.pumpAndSettle();
    expect(writes, isEmpty);
    expect(tester.widget<SwitchListTile>(a).value, isFalse);

    // Confirm writes with workspace epoch and expected previous Mac, then reads back.
    await tester.tap(a);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('compute-confirm')));
    await tester.pumpAndSettle();
    expect(writes, [
      {'id': 'A', 'guarded': true, 'expectedMacId': null, 'workspaceEpoch': 7}
    ]);
    expect(tester.widget<SwitchListTile>(a).value, isTrue);
    expect(tester.widget<SwitchListTile>(b).value, isFalse);

    // Switching to B moves the single grant and never leaves both authorized.
    await tester.ensureVisible(b);
    await tester.pumpAndSettle();
    await tester.tap(b);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('compute-confirm')));
    await tester.pumpAndSettle();
    expect(writes.last, {
      'id': 'B',
      'guarded': true,
      'expectedMacId': 'A',
      'workspaceEpoch': 7
    });
    expect(tester.widget<SwitchListTile>(a).value, isFalse);
    expect(tester.widget<SwitchListTile>(b).value, isTrue);
    expect(find.text('Only this Mac is shared with the assistant.'), findsOneWidget);

    // Removing the grant writes null with the expected Mac.
    await tester.tap(b);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('compute-confirm')));
    await tester.pumpAndSettle();
    expect(writes.last, {
      'id': null,
      'guarded': true,
      'expectedMacId': 'B',
      'workspaceEpoch': 7
    });
    expect(tester.widget<SwitchListTile>(a).value, isFalse);
    expect(tester.widget<SwitchListTile>(b).value, isFalse);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets(
      'concurrent change or target going offline while confirming aborts the write',
      (tester) async {
    final connections = <Map<String, Object?>>[_mac('A'), _mac('B')];
    final writes = <Map<Object?, Object?>>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'getActiveWorkspace':
          return {'mode': 'local', 'workspaceEpoch': 7};
        case 'getPairingOffers':
          return {'host': '', 'offers': []};
        case 'getPhoneAccessState':
          return {'supported': false, 'enabled': false};
        case 'getRemoteControlState':
          return {'supported': true, 'installed': false};
        case 'getDiscoveredComputers':
          return <Object?>[];
        case 'getComputerConnections':
          return [for (final row in connections) {...row}];
        case 'setAssistantMac':
          writes.add(Map<Object?, Object?>.from(call.arguments as Map));
          return null;
      }
      return null;
    });
    await tester.pumpWidget(const MaterialApp(home: DeviceAddPage()));
    await tester.pumpAndSettle();
    final a = find.byKey(const ValueKey('assistant-mac-A'));
    await tester.ensureVisible(a);
    await tester.pumpAndSettle();

    // Target goes offline while the confirmation dialog is open.
    await tester.tap(a);
    await tester.pumpAndSettle();
    connections.first['online'] = false;
    connections.first['state'] = 'offline';
    await tester.tap(find.byKey(const ValueKey('compute-confirm')));
    await tester.pumpAndSettle();
    expect(writes, isEmpty);
    expect(find.textContaining('Device or access changed'), findsOneWidget);
    expect(tester.widget<SwitchListTile>(a).value, isFalse);

    // Reconnection + a grant appearing concurrently also aborts.
    connections.first['online'] = true;
    connections.first['state'] = 'connected';
    await tester.tap(a);
    await tester.pumpAndSettle();
    connections[1]['assistantEnabled'] = true;
    await tester.tap(find.byKey(const ValueKey('compute-confirm')));
    await tester.pumpAndSettle();
    expect(writes, isEmpty);
    expect(find.textContaining('Device or access changed'), findsOneWidget);
    // The real selected grant is the only one shown as authorized.
    expect(tester.widget<SwitchListTile>(a).value, isFalse);
    expect(
      tester
          .widget<SwitchListTile>(find.byKey(const ValueKey('assistant-mac-B')))
          .value,
      isTrue,
    );
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('offline peer cannot be granted; failed or unverified writes never show authorized',
      (tester) async {
    final connections = <Map<String, Object?>>[
      _mac('A'),
      _mac('B')..['online'] = false,
    ];
    final writes = <Map<Object?, Object?>>[];
    var failWrite = false;
    var ignoreWrite = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'getActiveWorkspace':
          return {'mode': 'local', 'workspaceEpoch': 7};
        case 'getPairingOffers':
          return {'host': '', 'offers': []};
        case 'getPhoneAccessState':
          return {'supported': false, 'enabled': false};
        case 'getRemoteControlState':
          return {'supported': true, 'installed': false};
        case 'getDiscoveredComputers':
          return <Object?>[];
        case 'getComputerConnections':
          return [for (final row in connections) {...row}];
        case 'setAssistantMac':
          final args = Map<Object?, Object?>.from(call.arguments as Map);
          writes.add(args);
          if (failWrite) {
            throw PlatformException(
                code: 'assistant_mac_failed', message: 'synthetic write failure');
          }
          if (!ignoreWrite) {
            for (final row in connections) {
              row['assistantEnabled'] = args['id'] == row['id'];
            }
          }
          return null;
      }
      return null;
    });
    await tester.pumpWidget(const MaterialApp(home: DeviceAddPage()));
    await tester.pumpAndSettle();
    final a = find.byKey(const ValueKey('assistant-mac-A'));
    final b = find.byKey(const ValueKey('assistant-mac-B'));
    await tester.ensureVisible(a);
    await tester.pumpAndSettle();

    // B is offline: its switch is disabled and no dialog/write starts.
    expect(tester.widget<SwitchListTile>(b).value, isFalse);
    await tester.ensureVisible(b);
    await tester.pumpAndSettle();
    await tester.tap(b);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('compute-confirm')), findsNothing);
    expect(writes, isEmpty);

    // Native rejection: status unknown, no optimistic grant.
    failWrite = true;
    await tester.ensureVisible(a);
    await tester.pumpAndSettle();
    await tester.tap(a);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('compute-confirm')));
    await tester.pumpAndSettle();
    expect(writes, hasLength(1));
    expect(tester.widget<SwitchListTile>(a).value, isFalse);
    expect(find.textContaining('Access status unknown'), findsOneWidget);

    // Write accepted but readback still reports no grant: never claim authorized.
    failWrite = false;
    ignoreWrite = true;
    await tester.tap(a);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('compute-confirm')));
    await tester.pumpAndSettle();
    expect(writes, hasLength(2));
    expect(tester.widget<SwitchListTile>(a).value, isFalse);
    expect(find.textContaining('could not be verified'), findsOneWidget);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('re-entrant stale workspace and malformed multi-grant state stay closed',
      (tester) async {
    final connections = <Map<String, Object?>>[
      _mac('A')..['assistantEnabled'] = true,
      _mac('B')..['assistantEnabled'] = true,
    ];
    final writes = <Map<Object?, Object?>>[];
    var epoch = 7;
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'getActiveWorkspace':
          return {'mode': 'local', 'workspaceEpoch': epoch};
        case 'getPairingOffers':
          return {'host': '', 'offers': []};
        case 'getPhoneAccessState':
          return {'supported': false, 'enabled': false};
        case 'getRemoteControlState':
          return {'supported': true, 'installed': false};
        case 'getDiscoveredComputers':
          return <Object?>[];
        case 'getComputerConnections':
          return [for (final row in connections) {...row}];
        case 'setAssistantMac':
          writes.add(Map<Object?, Object?>.from(call.arguments as Map));
          return null;
      }
      return null;
    });
    await tester.pumpWidget(const MaterialApp(home: DeviceAddPage()));
    await tester.pumpAndSettle();
    final a = find.byKey(const ValueKey('assistant-mac-A'));
    final b = find.byKey(const ValueKey('assistant-mac-B'));
    // Two reported grants must not both appear authorized.
    expect(tester.widget<SwitchListTile>(a).value, isFalse);
    expect(tester.widget<SwitchListTile>(b).value, isFalse);
    expect(find.textContaining('Access state could not be verified'), findsOneWidget);

    // Normalize the mock state, open confirmation, then change workspace epoch.
    for (final row in connections) {
      row['assistantEnabled'] = false;
    }
    await tester.tap(find.byTooltip('Refresh'));
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(a).value, isFalse);
    await tester.ensureVisible(a);
    await tester.pumpAndSettle();
    await tester.tap(a);
    await tester.pumpAndSettle();
    epoch = 8;
    await tester.tap(find.byKey(const ValueKey('compute-confirm')));
    await tester.pumpAndSettle();
    expect(writes, isEmpty);
    expect(find.textContaining('Access status unknown'), findsOneWidget);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
}

Map<String, Object?> _mac(String id) => {
      'id': id,
      'label': id,
      'pairedAt': 10,
      'state': 'connected',
      'online': true,
      'tls': true,
      'revoked': false,
      'paired': true,
      'assistantEnabled': false,
    };
