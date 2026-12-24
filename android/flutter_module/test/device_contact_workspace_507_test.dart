import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/computer_workspace_page.dart';
import 'package:openmausbot_flutter/device_contact.dart';
import 'package:openmausbot_flutter/widgets/moze_product_components.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.openmausbot.android/frontend');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    MozeDeviceContactTrace.instance.clear('paired-507-test');
  });

  Map<String, Object?> computer() => <String, Object?>{
        'id': 'paired-507-test',
        'label': 'Synthetic Mac',
        'address': 'http://192.168.0.50:19010',
        'state': 'connected',
        'online': true,
      };

  Future<void> pump(
      WidgetTester tester, Future<Object?> Function(MethodCall) handler) async {
    messenger.setMockMethodCallHandler(channel, handler);
    await tester.pumpWidget(MaterialApp(
      home: ComputerWorkspacePage(computer: computer()),
    ));
    await tester.pumpAndSettle();
  }

  testWidgets(
      'workspace read failure is scoped and keeps device facets separate',
      (tester) async {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    await pump(tester, (call) async {
      switch (call.method) {
        case 'getComputerWorkspace':
          throw PlatformException(
              code: 'computer_offline', message: 'Synthetic offline');
        case 'getRemoteControlState':
          return {'supported': true, 'installed': true};
        default:
          return null;
      }
    });
    expect(find.byKey(const ValueKey('computer-workspace-scope-note')),
        findsOneWidget);
    final strip = find.byKey(const ValueKey('device-contact-paired-507-test'));
    await tester.scrollUntilVisible(strip, 200,
        scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('device-last-contact-paired-507-test')),
        findsOneWidget);
    final online = tester.widget<MozeStatusLabel>(
        find.byKey(const ValueKey('device-facet-paired-507-test-online')));
    expect(online.label, 'Device online \u00b7 Available');
    final workspace = tester.widget<MozeStatusLabel>(find.byKey(
        const ValueKey('device-facet-paired-507-test-workspaceReadable')));
    expect(workspace.label, 'Workspace readable \u00b7 Temporarily unavailable');
    final files = tester.widget<MozeStatusLabel>(find
        .byKey(const ValueKey('device-facet-paired-507-test-fileAccessible')));
    expect(files.label, 'Files accessible \u00b7 Not yet verified');
    final desktop = tester.widget<MozeStatusLabel>(find.byKey(
        const ValueKey('device-facet-paired-507-test-desktopControllable')));
    expect(desktop.label, 'Desktop controllable \u00b7 Not yet verified');
    expect(nowMs > 0, isTrue);
  });

  testWidgets(
      'successful workspace read marks only the workspace facet confirmed',
      (tester) async {
    final readAt = DateTime.now().millisecondsSinceEpoch;
    await pump(tester, (call) async {
      switch (call.method) {
        case 'getComputerWorkspace':
          return <String, Object?>{
            'state': 'connected',
            'id': 'paired-507-test',
            'label': 'Synthetic Mac',
            'address': 'http://192.168.0.50:19010',
            'serverName': 'Synthetic Mac',
            'bots': <Object?>[],
            'threads': <Object?>[],
            'engines': <Object?>[],
            'desktop': {'available': true, 'ready': true, 'running': true},
            'readAt': readAt,
          };
        case 'getRemoteControlState':
          return {'supported': true, 'installed': true};
        case 'getComputerDesktopState':
          return {'available': true, 'running': true};
        default:
          return null;
      }
    });
    final strip = find.byKey(const ValueKey('device-contact-paired-507-test'));
    await tester.scrollUntilVisible(strip, 200,
        scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    final workspace = tester.widget<MozeStatusLabel>(find.byKey(
        const ValueKey('device-facet-paired-507-test-workspaceReadable')));
    expect(workspace.label, 'Workspace readable \u00b7 Available');
    // Observing available desktop metadata is not a desktop-control check.
    final desktop = tester.widget<MozeStatusLabel>(find.byKey(
        const ValueKey('device-facet-paired-507-test-desktopControllable')));
    expect(desktop.label, 'Desktop controllable \u00b7 Allowed \u00b7 not yet verified');
    final mark = MozeDeviceContactTrace.instance.marksFor('paired-507-test');
    expect(mark.workspace, isNotNull);
  });
}
