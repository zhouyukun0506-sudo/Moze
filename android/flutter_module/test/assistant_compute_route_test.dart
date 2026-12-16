import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/core/moze_bridge.dart';
import 'package:openmausbot_flutter/widgets/assistant_compute_route.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final writes = <Map>[];
  int epoch = 7;
  bool remote = false;
  bool fail = false;
  bool ignoreWrite = false;
  int reads = 0;
  final peers = <Map<String, Object?>>[];
  Map<String, Object?> mac(String id,
          {bool grant = false, bool online = true}) =>
      {
        'id': id,
        'pairedAt': 10,
        'state': online ? 'connected' : 'offline',
        'online': online,
        'assistantEnabled': grant,
        'label': 'Lab',
        'tls': true,
      };
  setUp(() {
    writes.clear();
    epoch = 7;
    remote = false;
    fail = false;
    ignoreWrite = false;
    reads = 0;
    peers
      ..clear()
      ..add(mac('mac-A'));
    messenger.setMockMethodCallHandler(mozeFrontendChannel, (call) async {
      switch (call.method) {
        case 'getActiveWorkspace':
          return {
            'mode': remote ? 'mac' : 'local',
            'id': remote ? 'mac-A' : null,
            'workspaceEpoch': epoch
          };
        case 'getComputerConnections':
          reads++;
          return peers;
        case 'setAssistantMac':
          final args = call.arguments as Map;
          writes.add(args);
          if (fail) throw PlatformException(code: 'grantchanged');
          if (!ignoreWrite) {
            for (final peer in peers) {
              peer['assistantEnabled'] = args['id'] == peer['id'];
            }
          }
          return null;
        default:
          throw StateError(call.method);
      }
    });
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(mozeFrontendChannel, null);
    debugDefaultTargetPlatformOverride = null;
  });
  Future<void> start(WidgetTester tester, {bool large = false}) async {
    if (large) {
      await tester.binding.setSurfaceSize(const Size(320, 860));
      addTearDown(() => tester.binding.setSurfaceSize(null));
    }
    await tester.pumpWidget(MaterialApp(
      builder: (ctx, child) => MediaQuery(
          data: MediaQuery.of(ctx)
              .copyWith(textScaler: TextScaler.linear(large ? 2 : 1)),
          child: child!),
      home: AssistantComputeRoutePage(onManageDevices: () {}),
    ));
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, String key) async {
    final target = find.byKey(ValueKey('compute-$key'));
    await Scrollable.ensureVisible(tester.element(target), alignment: .5);
    await tester.pumpAndSettle();
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  testWidgets(
      'no implicit grant, explicit scope, confirm then re-probe, write and read back',
      (tester) async {
    await start(tester);
    expect(writes, isEmpty);
    await tap(tester, 'peer-mac-A');
    expect(find.textContaining('all eligible chats'), findsOneWidget);
    expect(writes, isEmpty);
    await tap(tester, 'confirm');
    expect(writes, [
      {
        'id': 'mac-A',
        'guarded': true,
        'expectedMacId': null,
        'workspaceEpoch': 7
      }
    ]);
    expect(reads, 3);
    expect(find.text('Access allowed'), findsOneWidget);
    await tap(tester, 'off');
    await tap(tester, 'confirm');
    expect(writes.last, {
      'id': null,
      'guarded': true,
      'expectedMacId': 'mac-A',
      'workspaceEpoch': 7
    });
    expect(find.text('Access allowed'), findsNothing);
  });
  testWidgets('cancel and stale workspace do not dispatch', (tester) async {
    await start(tester);
    await tap(tester, 'peer-mac-A');
    await tap(tester, 'cancel');
    expect(writes, isEmpty);
    await tap(tester, 'peer-mac-A');
    epoch++;
    await tap(tester, 'confirm');
    expect(writes, isEmpty);
    expect(find.textContaining('Access status unknown'), findsOneWidget);
  });
  testWidgets('remote workspace is read blocked', (tester) async {
    remote = true;
    await start(tester);
    expect(reads, 0);
    expect(writes, isEmpty);
    expect(find.textContaining('phone workspace'), findsOneWidget);
  });
  testWidgets(
      'mutation aborted if authorization changed while confirmation was open',
      (tester) async {
    peers.add(mac('mac-B'));
    await start(tester);
    await tap(tester, 'peer-mac-A');
    peers[1]['assistantEnabled'] = true;
    await tap(tester, 'confirm');
    expect(writes, isEmpty);
    expect(find.textContaining('Device or access changed'), findsOneWidget);
  });
  testWidgets(
      're-pairing a target with same id invalidates authorization prompt',
      (tester) async {
    await start(tester);
    await tap(tester, 'peer-mac-A');
    peers.first['pairedAt'] = 123;
    await tap(tester, 'confirm');
    expect(writes, isEmpty);
  });
  testWidgets(
      'offline grant can be removed; plaintext and offline peers cannot be granted',
      (tester) async {
    peers.first = mac('mac-A', grant: true, online: false);
    peers.add(mac('mac-B')..['tls'] = false);
    await start(tester);
    await tester.tapAt(
        tester.getCenter(find.byKey(const ValueKey('compute-peer-mac-B'))));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    await tap(tester, 'off');
    await tap(tester, 'confirm');
    expect(writes.single['id'], isNull);
    await tester.tapAt(
        tester.getCenter(find.byKey(const ValueKey('compute-peer-mac-A'))));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
  });
  testWidgets('ambiguous ids fail closed', (tester) async {
    peers.add(mac('mac-A'));
    await start(tester);
    expect(find.textContaining('Could not verify'), findsOneWidget);
    expect(writes, isEmpty);
  });
  testWidgets('rejected write never creates optimistic ready status',
      (tester) async {
    fail = true;
    await start(tester);
    await tap(tester, 'peer-mac-A');
    await tap(tester, 'confirm');
    expect(writes, hasLength(1));
    expect(find.text('Access allowed'), findsNothing);
    expect(find.textContaining('Access status unknown'), findsOneWidget);
  });
  testWidgets('post-commit verification catches a missing grant',
      (tester) async {
    ignoreWrite = true;
    await start(tester);
    await tap(tester, 'peer-mac-A');
    await tap(tester, 'confirm');
    expect(find.textContaining('could not be verified'), findsOneWidget);
    expect(writes, hasLength(1));
  });
  testWidgets('320 dp, 200% text, long label, reader remains scrollable',
      (tester) async {
    peers.first['label'] = '极长的电脑名称与标签' * 7;
    await start(tester, large: true);
    await tap(tester, 'peer-mac-A');
    expect(tester.takeException(), isNull);
    await tap(tester, 'cancel');
    expect(tester.takeException(), isNull);
    expect(writes, isEmpty);
  });
}
