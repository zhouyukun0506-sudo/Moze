import 'package:fl_clash/ui/shape.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/core/moze_bridge.dart';
import 'package:openmausbot_flutter/engine_setup_page.dart';
import 'package:openmausbot_flutter/main.dart'
    show AppearancePage, HelpAboutPage;
import 'package:openmausbot_flutter/widgets/moze_notice.dart';
import 'package:openmausbot_flutter/widgets/moze_theme.dart';
import 'package:openmausbot_flutter/widgets/phone_collaboration.dart';

void _size(WidgetTester t, Size size) {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = size;
  addTearDown(t.view.reset);
}

Widget _surface(Widget child, {bool mac = false, double scale = 1}) =>
    MaterialApp(
      theme: buildMozeTheme(
        Brightness.light,
        amoled: false,
        platform: mac ? TargetPlatform.macOS : TargetPlatform.android,
      ),
      builder: (context, page) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(scale)),
        child: page!,
      ),
      home: child,
    );

void main() {
  testWidgets('503: a local Mac engine is not described as a phone', (t) async {
    await t.pumpWidget(
      _surface(
        const EngineSetupPage(
          engine: {
            'driverKind': 'studio',
            'instanceId': 'local',
            'name': 'Studio',
            'ready': true,
            'authenticated': true,
          },
        ),
        mac: true,
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('This Mac'), findsOneWidget);
    expect(find.text('This phone'), findsNothing);
    final input = t.widget<TextField>(find.byType(TextField).first);
    expect(input.style?.fontFamily, 'monospace');
    expect(input.controller?.text, 'studio');
    expect(
      input.decoration!
          .applyDefaults(
            Theme.of(t.element(find.byType(TextField).first))
                .inputDecorationTheme,
          )
          .border,
      isA<AppInputBorder>(),
    );
  });

  testWidgets(
    '503: sparse documentation distinguishes missing values from failure',
    (t) async {
      final messenger = t.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(mozeFrontendChannel, (call) async {
        expect(call.method, 'getAboutInfo');
        return <String, Object?>{'harnessPort': 0, 'serverVersion': null};
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(mozeFrontendChannel, null),
      );
      await t.pumpWidget(_surface(const HelpAboutPage()));
      await t.pumpAndSettle();
      expect(find.textContaining('?'), findsNothing);
      expect(find.text('Not answering'), findsOneWidget);
      expect(find.text('0'), findsOneWidget);
      expect(find.text('—'), findsWidgets);
      expect(t.takeException(), isNull);
    },
  );

  for (final mac in [false, true]) {
    testWidgets('503: feedback allows title and action taps (mac=$mac)', (
      t,
    ) async {
      _size(t, mac ? const Size(920, 460) : const Size(390, 730));
      var taps = 0;
      await t.pumpWidget(
        _surface(
          Scaffold(
            appBar: AppBar(
              title: const Text('Studio'),
              actions: [
                IconButton(
                  onPressed: () => taps++,
                  tooltip: 'Reload',
                  icon: const Icon(Icons.refresh),
                ),
              ],
            ),
            body: const Center(child: Text('Reading')),
          ),
          mac: mac,
        ),
      );
      final context = t.element(find.text('Reading'));
      for (final message in ['Copied', 'Reading position saved']) {
        showMozeNotice(context, message);
        await t.pumpAndSettle();
        final notice = t.getRect(
          find.byKey(const ValueKey('moze-passive-notice')),
        );
        expect(notice.top, greaterThan(t.getRect(find.byType(AppBar)).bottom));
        expect(find.text(message), findsOneWidget);
        await t.tap(find.byTooltip('Reload'));
        await t.pump();
      }
      expect(taps, 2);
      await t.pump(const Duration(seconds: 7));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('moze-passive-notice')), findsNothing);
    });
  }

  testWidgets(
    '503: 320dp / 200% appearance options stay next to their radio and act once',
    (t) async {
      _size(t, const Size(320, 840));
      final selections = <String>[];
      await t.pumpWidget(
        _surface(
          AppearancePage(mode: 'system', onChanged: selections.add),
          scale: 2,
        ),
      );
      await t.pumpAndSettle();
      await t.ensureVisible(find.text('AMOLED'));
      await t.pumpAndSettle();
      final option = find.ancestor(
        of: find.text('AMOLED'),
        matching: find.byType(RadioListTile<String>),
      );
      final radio = find.descendant(
        of: option,
        matching: find.byType(Radio<String>),
      );
      final title = t.getRect(find.text('AMOLED'));
      expect(t.getCenter(radio).dy, inInclusiveRange(title.top, title.bottom));
      await t.tap(find.text('AMOLED'));
      await t.pumpAndSettle();
      expect(selections, ['amoled']);
      expect(t.takeException(), isNull);
    },
  );

  for (final scale in [1.0, 2.0]) {
    testWidgets(
      '503: narrow duration selector, no reflow or preapproval at scale $scale',
      (t) async {
        _size(t, const Size(320, 750));
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        final calls = <String>[];
        final messenger = t.binding.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(mozeFrontendChannel, (call) async {
          calls.add(call.method);
          return {
            'peerId': 'studio',
            'manualPaused': false,
            'enabled': false,
            'paused': false,
            'online': false,
            'running': false,
            'scopes': <String>[],
            'expiresAt': 0,
          };
        });
        addTearDown(
          () => messenger.setMockMethodCallHandler(mozeFrontendChannel, null),
        );
        await t.pumpWidget(
          _surface(
            const Scaffold(
              body: SingleChildScrollView(
                padding: EdgeInsets.all(16),
                child: PhoneCollaborationPanel(
                  computer: {
                    'id': 'studio',
                    'deviceId': 'handset',
                    'pairedAt': 41,
                    'label': 'Studio',
                  },
                  canStart: true,
                ),
              ),
            ),
            scale: scale,
          ),
        );
        await t.pumpAndSettle();
        final options = find.byKey(const ValueKey('grant-options'));
        await t.ensureVisible(options);
        await t.tap(options);
        await t.pumpAndSettle();
        final confirm = find.byKey(const ValueKey('grant-confirm'));
        final confirmY = t.getTopLeft(confirm).dy;
        for (final term in [720, 1, 168, 24]) {
          final key = find.byKey(ValueKey('grant-hours-$term'));
          await t.ensureVisible(key);
          await t.pumpAndSettle();
          expect(key.hitTestable(), findsOneWidget);
          final before = t.getTopLeft(confirm).dy;
          await t.tap(key);
          await t.pumpAndSettle();
          expect(t.getTopLeft(confirm).dy, closeTo(before, .1));
          expect(t.getSize(key).shortestSide, greaterThanOrEqualTo(44));
        }
        expect(confirmY, isPositive);
        expect(calls.every((c) => c == 'getPhoneCollaboration'), isTrue);
        await t.pumpWidget(const SizedBox.shrink());
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
      },
    );
  }
}
