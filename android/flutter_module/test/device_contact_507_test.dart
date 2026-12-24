import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/device_contact.dart';
import 'package:openmausbot_flutter/widgets/moze_device_contact.dart';
import 'package:openmausbot_flutter/widgets/moze_product_components.dart';
import 'package:openmausbot_flutter/widgets/paired_phone_panel.dart';

void main() {
  final now = DateTime.fromMillisecondsSinceEpoch(1800000000000);

  test('each capability is confirmed independently and stale receipts expire',
      () {
    final contact = MozeDeviceContact(
      deviceKey: 'synthetic-device',
      onlineConfirmed: true,
      lastContactAt: now.subtract(const Duration(minutes: 30)),
      workspaceConfirmedAt: now.subtract(const Duration(seconds: 20)),
      fileConfirmedAt: now.subtract(const Duration(minutes: 10)),
      desktopCapability: false,
      staleAfter: const Duration(minutes: 2),
    );
    expect(contact.status(MozeDeviceFacet.online, now).state,
        MozeFacetState.confirmed);
    expect(contact.status(MozeDeviceFacet.workspaceReadable, now).state,
        MozeFacetState.confirmed);
    expect(contact.status(MozeDeviceFacet.fileAccessible, now).state,
        MozeFacetState.unverified);
    expect(contact.status(MozeDeviceFacet.desktopControllable, now).state,
        MozeFacetState.notAllowed);
    expect(contact.effectiveLastContact(now), now);
  });

  test('missing evidence stays unverified instead of implying control', () {
    final offline = MozeDeviceContact(
      deviceKey: 'synthetic-device',
      onlineConfirmed: false,
      lastContactAt: now.subtract(const Duration(hours: 1)),
      workspaceConfirmedAt: null,
      desktopCapability: true,
      desktopConfirmedAt: null,
    );
    for (final facet in MozeDeviceFacet.values) {
      if (facet == MozeDeviceFacet.online) continue;
      expect(offline.status(facet, now).state, MozeFacetState.unverified,
          reason: '$facet should not be inferred');
    }
    expect(offline.status(MozeDeviceFacet.online, now).state,
        MozeFacetState.unverified);
    expect(offline.effectiveLastContact(now),
        now.subtract(const Duration(hours: 1)));

    final revoked = MozeDeviceContact(
      deviceKey: 'synthetic-device',
      onlineConfirmed: true,
      pairingValid: false,
    );
    for (final facet in MozeDeviceFacet.values) {
      expect(revoked.status(facet, now).state, MozeFacetState.notAllowed);
    }
  });

  test('paired phone builder separates live presence from grants and receipts',
      () {
    final live = MozeDeviceContact.forPairedPhone(
      deviceKey: 'synthetic-phone',
      connected: true,
      pending: false,
      lastSeenAt: now.subtract(const Duration(minutes: 20)),
      capabilitiesConfirmed: true,
      fileAccess: true,
      desktopControlAccess: true,
      now: now,
    );
    expect(live.status(MozeDeviceFacet.online, now).state,
        MozeFacetState.confirmed);
    expect(live.status(MozeDeviceFacet.workspaceReadable, now).state,
        MozeFacetState.unverified);
    expect(live.status(MozeDeviceFacet.fileAccessible, now).state,
        MozeFacetState.unverified);
    expect(live.status(MozeDeviceFacet.desktopControllable, now).state,
        MozeFacetState.unverified);

    final denied = MozeDeviceContact.forPairedPhone(
      deviceKey: 'synthetic-phone',
      connected: true,
      pending: false,
      lastSeenAt: null,
      capabilitiesConfirmed: true,
      fileAccess: false,
      desktopControlAccess: false,
      now: now,
    );
    expect(denied.status(MozeDeviceFacet.fileAccessible, now).state,
        MozeFacetState.notAllowed);
    expect(denied.status(MozeDeviceFacet.desktopControllable, now).state,
        MozeFacetState.notAllowed);

    final legacy = MozeDeviceContact.forPairedPhone(
      deviceKey: 'synthetic-legacy',
      connected: false,
      pending: false,
      lastSeenAt: now.subtract(const Duration(minutes: 5)),
      capabilitiesConfirmed: false,
      fileAccess: true,
      desktopControlAccess: true,
      now: now,
    );
    expect(legacy.status(MozeDeviceFacet.online, now).state,
        MozeFacetState.unverified);
    expect(legacy.status(MozeDeviceFacet.fileAccessible, now).state,
        MozeFacetState.unverified);
    expect(legacy.status(MozeDeviceFacet.desktopControllable, now).state,
        MozeFacetState.unverified);
  });

  test(
      'computer builder uses workspace readAt and trace receipts with freshness',
      () {
    final trace = MozeDeviceContactTrace();
    trace.markFileVerified('mac-1', now.subtract(const Duration(seconds: 5)));
    final computer = <String, Object?>{
      'id': 'mac-1',
      'state': 'connected',
      'online': true,
      'desktop': {'ready': true, 'available': true},
    };
    final workspace = <String, Object?>{
      'id': 'mac-1',
      'state': 'connected',
      'readAt':
          now.subtract(const Duration(seconds: 12)).millisecondsSinceEpoch,
    };
    final contact = MozeDeviceContact.forComputer(
      computer,
      workspace: workspace,
      trace: trace,
      now: now,
    );
    expect(contact.status(MozeDeviceFacet.online, now).state,
        MozeFacetState.confirmed);
    expect(contact.status(MozeDeviceFacet.workspaceReadable, now).state,
        MozeFacetState.confirmed);
    expect(contact.status(MozeDeviceFacet.fileAccessible, now).state,
        MozeFacetState.confirmed);
    // Desktop availability observed by a read is not a control confirmation.
    expect(contact.status(MozeDeviceFacet.desktopControllable, now).state,
        MozeFacetState.unverified);

    final staleWorkspace = <String, Object?>{
      'id': 'mac-1',
      'state': 'connected',
      'readAt': now.subtract(const Duration(minutes: 6)).millisecondsSinceEpoch,
    };
    final stale = MozeDeviceContact.forComputer(
      computer,
      workspace: staleWorkspace,
      trace: trace,
      now: now,
    );
    expect(stale.status(MozeDeviceFacet.workspaceReadable, now).state,
        MozeFacetState.unverified);

    final failed = MozeDeviceContact.forComputer(
      computer,
      workspaceFailed: true,
      trace: trace,
      now: now,
    );
    expect(failed.status(MozeDeviceFacet.workspaceReadable, now).state,
        MozeFacetState.failed);

    final revoked = MozeDeviceContact.forComputer(
      {...computer, 'state': 'revoked', 'online': false},
      now: now,
    );
    expect(revoked.status(MozeDeviceFacet.online, now).state,
        MozeFacetState.notAllowed);
  });

  testWidgets('paired phone panel shows contact time and separate facet states',
      (tester) async {
    final rows = <String, Object?>{
      'pairedPhones': [
        {
          'id': 'phone-live',
          'name': 'Synthetic phone',
          'modelName': 'Pixel Test',
          'lastSeenAt': now.millisecondsSinceEpoch,
          'connected': true,
          'pending': false,
          'capabilitiesVersion': 2,
          'capabilitiesConfirmed': true,
          'desktopViewAccess': true,
          'desktopControlAccess': true,
          'desktopFileAccess': false,
          'desktopExecAccess': false,
          'cloudDesktopAccess': false,
          'browserControlAccess': false,
        },
        {
          'id': 'phone-legacy',
          'name': 'Legacy phone',
          'modelName': 'Old Phone',
          'lastSeenAt':
              now.subtract(const Duration(hours: 1)).millisecondsSinceEpoch,
          'connected': false,
          'pending': false,
          'capabilitiesVersion': 0,
          'capabilitiesConfirmed': false,
          'desktopViewAccess': true,
          'desktopControlAccess': false,
          'desktopFileAccess': false,
          'desktopExecAccess': false,
          'cloudDesktopAccess': false,
          'browserControlAccess': false,
        },
      ],
    };
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: PairedPhonePanel(
            phones: PairedPhone.read(rows),
            busy: false,
            clock: () => now,
            onRefresh: () {},
            onChange: (_, __) {},
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    final online = tester.widget<MozeStatusLabel>(
        find.byKey(const ValueKey('device-facet-phone-live-online')));
    expect(online.label, 'Device online · Available');
    expect(online.tone, MozeTone.active);

    final workspace = tester.widget<MozeStatusLabel>(find
        .byKey(const ValueKey('device-facet-phone-live-workspaceReadable')));
    expect(workspace.label, 'Workspace readable · Allowed · not yet verified');

    final files = tester.widget<MozeStatusLabel>(
        find.byKey(const ValueKey('device-facet-phone-live-fileAccessible')));
    expect(files.label, 'Files accessible · Not allowed');

    final desktop = tester.widget<MozeStatusLabel>(find
        .byKey(const ValueKey('device-facet-phone-live-desktopControllable')));
    expect(desktop.label, 'Desktop controllable · Allowed · not yet verified');

    final legacyDesktop = tester.widget<MozeStatusLabel>(find.byKey(
        const ValueKey('device-facet-phone-legacy-desktopControllable')));
    expect(legacyDesktop.label, 'Desktop controllable · Not yet verified');

    final lastContact = tester.widget<Text>(
        find.byKey(const ValueKey('device-last-contact-phone-legacy')));
    expect(lastContact.data, contains('Last successful contact:'));
    expect(lastContact.data, isNot(contains('not yet verified')));
    expect(find.byKey(const ValueKey('paired-phone-capability-note')),
        findsOneWidget);
  });

  testWidgets(
      'computer strip shows unverified facets until independently confirmed',
      (tester) async {
    final contact = MozeDeviceContact.forComputer(
      <String, Object?>{
        'id': 'mac-synthetic',
        'state': 'offline',
        'online': false,
      },
      now: now,
    );
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: MozeDeviceContactStrip(contact: contact, clock: () => now),
      ),
    ));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<Text>(
              find.byKey(const ValueKey('device-last-contact-mac-synthetic')))
          .data,
      'Last successful contact: not yet verified',
    );
    final online = tester.widget<MozeStatusLabel>(
        find.byKey(const ValueKey('device-facet-mac-synthetic-online')));
    expect(online.label, 'Device online · Not yet verified');
  });
}
