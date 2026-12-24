import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/devices_add_page.dart';
import 'package:openmausbot_flutter/widgets/paired_phone_panel.dart';

const _channel = MethodChannel('com.openmausbot.android/frontend');

class _PermissionFixture {
  bool tlsFailed = false;
  bool identityChanged = false;
  int reloads = 0;
  final calls = <MethodCall>[];
  final Map<String, Map<String, Object?>> grants = {
    'phone-new': {
      'cloudDesktopAccess': false,
      'browserControlAccess': false,
      'desktopViewAccess': true,
      'desktopControlAccess': true,
      'desktopFileAccess': false,
      'desktopExecAccess': false,
      'capabilitiesVersion': 2,
      'capabilitiesConfirmed': true,
    },
    'phone-old': {
      'cloudDesktopAccess': true,
      'browserControlAccess': false,
      'desktopViewAccess': false,
      'desktopControlAccess': false,
      'desktopFileAccess': false,
      'desktopExecAccess': false,
      'capabilitiesVersion': 0,
      'capabilitiesConfirmed': false,
    },
  };

  Map<String, Object?> state() => {
        'supported': true,
        'enabled': true,
        'ready': !tlsFailed,
        'tls': !tlsFailed,
        'endToEndEncrypted': !tlsFailed,
        'tlsRequired': true,
        'protocol': tlsFailed ? 'disabled' : 'https',
        'listening': !tlsFailed,
        'tlsError': tlsFailed ? 'certificate directory is read-only' : null,
        'tlsIdentityChanged': identityChanged,
        'tlsFingerprint': 'abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789',
        'address': tlsFailed ? null : '192.168.1.20:19010',
        'devicesUnreadable': false,
        'pairingProgress': {'openRef': null, 'receipt': null},
        'pairedPhones': [
          {
            'id': 'phone-new',
            'name': 'New phone',
            'modelName': 'Pixel',
            'lastSeenAt': 1780000000000,
            'connected': true,
            'pending': false,
            ...grants['phone-new']!,
          },
          {
            'id': 'phone-old',
            'name': 'Old phone',
            'modelName': 'Old model',
            'lastSeenAt': 1780000000000,
            'connected': false,
            'pending': false,
            ...grants['phone-old']!,
          },
        ],
      };

  Future<Object?> handle(MethodCall call) async {
    calls.add(call);
    switch (call.method) {
      case 'getPairingOffers':
        return {'offers': <Object?>[]};
      case 'getPhoneAccessState':
        reloads++;
        return state();
      case 'setPairedPhoneCapability':
        final args = Map<String, Object?>.from(call.arguments as Map);
        final id = args['id'] as String;
        final allowed = args['allowed'] as bool;
        final row = grants[id]!;
        const keys = {
          'viewScreen': 'desktopViewAccess',
          'controlInput': 'desktopControlAccess',
          'fileTransfer': 'desktopFileAccess',
          'cloudDesktop': 'cloudDesktopAccess',
          'browserControl': 'browserControlAccess',
          'commandExecution': 'desktopExecAccess',
        };
        final key = keys[args['capability'] as String]!;
        row[key] = allowed;
        return {'ok': true, 'id': id};
      case 'reverifyCompanionTls':
        identityChanged = false;
        return null;
      case 'createPairingOffer':
        return {
          'id': 'offer-new',
          'code': '123456',
          'pairingRef': 'ref-new',
          'expiresAt': DateTime.now().millisecondsSinceEpoch + 120000,
        };
      default:
        return null;
    }
  }
}

Future<void> _mount(WidgetTester tester, _PermissionFixture fixture) async {
  tester.view.physicalSize = const Size(1080, 1700);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(_channel, fixture.handle);
  addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(_channel, null));
  await tester.pumpWidget(const MaterialApp(home: DeviceAddPage()));
  await tester.pumpAndSettle();
}

Finder _capability(String phone, String key) =>
    find.byKey(ValueKey('phone-capability-$phone-$key'));

void main() {
  final mac = TargetPlatformVariant.only(TargetPlatform.macOS);

  testWidgets('lists authorized items per phone and revokes one grant without unpairing',
      (tester) async {
    final fixture = _PermissionFixture();
    await _mount(tester, fixture);

    expect(find.textContaining('View screen'), findsWidgets);
    expect(find.textContaining('Control input'), findsWidgets);
    expect(find.textContaining('File transfer'), findsWidgets);
    expect(find.textContaining('Assistant: Cloud desktop'), findsWidgets);
    expect(find.textContaining('Assistant: Browser control'), findsWidgets);
    expect(find.textContaining('Assistant: Command execution'), findsWidgets);
    expect(
        find.descendant(
            of: _capability('phone-new', 'viewScreen'),
            matching: find.textContaining('Allowed')),
        findsOneWidget);

    // Revoke control input only; the phone remains paired and view stays on.
    await tester.ensureVisible(_capability('phone-new', 'controlInput'));
    await tester.tap(_capability('phone-new', 'controlInput'));
    await tester.pumpAndSettle();
    final call = fixture.calls.lastWhere((c) => c.method == 'setPairedPhoneCapability');
    expect(call.arguments, {'id': 'phone-new', 'capability': 'controlInput', 'allowed': false});
    expect(
        find.descendant(
            of: _capability('phone-new', 'viewScreen'),
            matching: find.textContaining('Allowed')),
        findsOneWidget);
    expect(
        find.descendant(
            of: _capability('phone-new', 'controlInput'),
            matching: find.textContaining('Off')),
        findsOneWidget);
    expect(find.text('New phone'), findsOneWidget);

    // Legacy phone: desktop grants are disabled with an upgrade hint, while
    // the existing explicit cloud desktop grant can still be revoked.
    expect(find.byKey(const ValueKey('phone-capabilities-legacy-phone-old')), findsOneWidget);
    expect(find.textContaining('Update Moze on your phone'), findsOneWidget);
    expect(
        tester.widget<OutlinedButton>(_capability('phone-old', 'viewScreen')).onPressed,
        isNull);
    expect(
        tester.widget<OutlinedButton>(_capability('phone-old', 'cloudDesktop')).onPressed,
        isNotNull);
    await tester.ensureVisible(_capability('phone-old', 'cloudDesktop'));
    await tester.tap(_capability('phone-old', 'cloudDesktop'));
    await tester.pumpAndSettle();
    expect(
        fixture.calls.lastWhere((c) => c.method == 'setPairedPhoneCapability').arguments,
        {'id': 'phone-old', 'capability': 'cloudDesktop', 'allowed': false});
    expect(find.text('Old phone'), findsOneWidget);
  }, variant: mac);

  testWidgets('shows real TLS protocol, failure and certificate-change state with re-verify',
      (tester) async {
    final fixture = _PermissionFixture()..tlsFailed = true;
    await _mount(tester, fixture);

    expect(find.text('Listener off'), findsOneWidget);
    expect(find.text('TLS Pinned'), findsNothing);
    expect(find.byKey(const ValueKey('phone-access-tls-error')), findsOneWidget);
    expect(find.textContaining('certificate directory is read-only'), findsWidgets);
    expect(find.byKey(const ValueKey('phone-access-tls-identity')), findsNothing);
    expect(find.byKey(const ValueKey('phone-access-address')), findsNothing);

    // Healthy TLS with a pending certificate change: show protocol and identity
    // warning, then record verification and clear it.
    fixture
      ..tlsFailed = false
      ..identityChanged = true;
    await tester.tap(find.byKey(const ValueKey('refresh-phones')));
    await tester.pumpAndSettle();
    expect(find.text('TLS Pinned'), findsOneWidget);
    expect(find.text('Protocol: https'), findsOneWidget);
    expect(find.byKey(const ValueKey('phone-access-tls-identity')), findsOneWidget);
    expect(find.byKey(const ValueKey('recreate-pairing-after-tls')), findsOneWidget);

    await tester.ensureVisible(find.byKey(const ValueKey('reverify-companion-tls')));
    await tester.tap(find.byKey(const ValueKey('reverify-companion-tls')));
    await tester.pumpAndSettle();
    expect(fixture.calls.where((c) => c.method == 'reverifyCompanionTls'), isEmpty);
    await tester.tap(find.byKey(const ValueKey('confirm-reverify-companion-tls')));
    await tester.pumpAndSettle();
    expect(fixture.calls.where((c) => c.method == 'reverifyCompanionTls'), hasLength(1));
    expect(find.byKey(const ValueKey('phone-access-tls-identity')), findsNothing);
    expect(find.text('TLS Pinned'), findsOneWidget);
  }, variant: mac);

  testWidgets('compact panel wraps authorization controls at 320dp and 200% text',
      (tester) async {
    tester.view.physicalSize = const Size(320, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final fixture = _PermissionFixture();
    final calls = <String>[];
    final rows = fixture.state();
    final phones = rows['pairedPhones'] as List;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: MediaQuery(
      data: const MediaQueryData(textScaler: TextScaler.linear(2)),
      child: SingleChildScrollView(
        child: PairedPhonePanel(
          phones: PairedPhone.read({
            'pairedPhones': phones,
          }),
          busy: false,
          onRefresh: () {},
          onChange: (_, __) {},
          onSetCapability: (phone, capability, allowed) =>
              calls.add('${phone.id}:$capability:$allowed'),
        ),
      ),
    ))));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('phone-capability-phone-new-viewScreen')), findsOneWidget);
    expect(tester.takeException(), isNull);
  }, variant: mac);
}
