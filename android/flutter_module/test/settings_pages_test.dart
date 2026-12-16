import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/devices_add_page.dart';
import 'package:openmausbot_flutter/app_message_card.dart';
import 'package:openmausbot_flutter/main.dart'
    show FeaturesSettingsPage, HelpAboutPage, messageCarriesSuperBrain;
import 'package:openmausbot_flutter/moze_layout.dart';
import 'package:openmausbot_flutter/usage_traces_page.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.openmausbot.android/frontend');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  testWidgets('Help subpage applies saved section visibility', (tester) async {
    MozeLayoutStore.shared.config = MozeLayoutConfig.defaults()
      ..pages['help'] = [
        {'id': 'content', 'visible': false}
      ];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'getAboutInfo') {
        return <String, Object?>{
          'appVersion': '0.1.193',
          'packageName': 'app.moze.android',
          'sourceUrl': '',
          'docsUrl': '',
        };
      }
      return null;
    });
    addTearDown(
        () => MozeLayoutStore.shared.config = MozeLayoutConfig.defaults());

    await tester.pumpWidget(const MaterialApp(home: HelpAboutPage()));
    await tester.pumpAndSettle();
    expect(find.text('Help and about'), findsOneWidget);
    expect(find.text('Moze'), findsNothing);

    MozeLayoutStore.shared.config.pages['help'] = [
      {'id': 'content', 'visible': true}
    ];
    await tester.pumpWidget(
        const MaterialApp(home: HelpAboutPage(key: ValueKey('visible'))));
    await tester.pumpAndSettle();
    expect(find.text('Moze'), findsOneWidget);
  });

  testWidgets('usage traces page lists runs, totals and export',
      (tester) async {
    final calls = <String>[];
    Map<Object?, Object?>? lastArgs;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      lastArgs = Map<Object?, Object?>.from((call.arguments as Map?) ?? {});
      return switch (call.method) {
        'getUsageTraces' => <String, Object?>{
            'fromDay': '2026-11-06',
            'toDay': '2026-12-06',
            'roots': [
              {
                'id': 'root-1',
                'title': 'Fix the release build',
                'source': 'person',
                'startedAt': 1796534523074,
                'endedAt': 1796534533692,
                'durationMs': 10614,
                'timed': true,
                'running': false,
                'botNames': ['Flash1017'],
                'tokens': 12345,
                'input': 12000,
                'output': 345,
                'errors': 0,
                'costUsd': 0.042,
              },
            ],
            'totals': {
              'tokens': 12345,
              'input': 12000,
              'output': 345,
              'durationMs': 10614,
              'steps': 3,
              'errors': 0,
              'costUsd': 0.042,
            },
            'insights': {'activeDays': 1, 'turns': 1},
            'next': 50,
          },
        'exportUsageCsv' => <String, Object?>{
            'name': 'usage.csv',
            'shared': true
          },
        _ => null,
      };
    });

    await tester.pumpWidget(const MaterialApp(home: UsageTracesPage()));
    await tester.pumpAndSettle();

    expect(find.text('Run traces and cost'), findsOneWidget);
    expect(find.text('Fix the release build'), findsOneWidget);
    expect(find.text('Last 30 days'), findsOneWidget);
    expect(find.textContaining('12.3K'), findsWidgets);
    expect(find.text('\$0.04'), findsWidgets);
    expect(find.text('Load more'), findsOneWidget);
    expect(lastArgs?['days'], 30);

    await tester.tap(find.text('Last 7 days'));
    await tester.pumpAndSettle();
    expect(lastArgs?['days'], 7);

    await tester.tap(find.byTooltip('Export CSV'));
    await tester.pumpAndSettle();
    expect(calls, contains('exportUsageCsv'));
    expect(find.textContaining('usage.csv'), findsOneWidget);
  });

  testWidgets('usage traces page opens a run detail sheet', (tester) async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'getUsageTraces') {
        return <String, Object?>{
          'roots': [
            {
              'id': 'root-1',
              'title': 'Fix the release build',
              'source': 'person',
              'startedAt': 1796534523074,
              'durationMs': 10614,
              'tokens': 12345,
              'costUsd': 0.042,
            },
          ],
          'totals': {'tokens': 12345, 'durationMs': 10614},
        };
      }
      if (call.method == 'getUsageTraceDetail') {
        return <String, Object?>{
          'root': {
            'id': 'root-1',
            'title': 'Fix the release build',
            'durationMs': 10614,
            'tokens': 12345,
            'costUsd': 0.042,
            'source': 'person',
          },
          'turns': [
            {
              'id': 'turn-1',
              'botName': 'Flash1017',
              'model': 'opencode-go/deepseek-v4.1-flash',
              'driverKind': 'opencodeGo',
              'status': 'ok',
              'durationMs': 9000,
              'input': 12000,
              'output': 345,
              'costUsd': 0.04,
              'steps': [
                {'id': 's1', 'startedAt': 1, 'tokenTotal': 100},
              ],
            },
          ],
        };
      }
      return null;
    });

    await tester.pumpWidget(const MaterialApp(home: UsageTracesPage()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Fix the release build'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('usage-trace-detail')), findsOneWidget);
    expect(find.text('Flash1017'), findsOneWidget);
    expect(find.textContaining('opencodeGo'), findsOneWidget);
  });

  testWidgets('device add page creates and cancels a pairing code',
      (tester) async {
    var created = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'getRemoteControlState':
          return {'supported': true, 'installed': false};
        case 'getPhoneAccessState':
          return {
            'supported': true,
            'enabled': true,
            'ready': true,
            'address': '192.168.0.63:19010',
          };
        case 'getComputerConnections':
          return <Object?>[];
        case 'getPairingOffers':
          return <String, Object?>{
            'host': '192.168.0.63:19010',
            'offers': created
                ? [
                    {
                      'id': 'code-1',
                      'code': '123456',
                      'expiresAt': 1796539999000,
                    },
                  ]
                : const [],
          };
        case 'createPairingOffer':
          created = true;
          return <String, Object?>{
            'id': 'code-1',
            'code': '123456',
            'expiresAt': 1796539999000,
          };
        case 'cancelPairingOffer':
          created = false;
          return null;
      }
      return null;
    });

    await tester.pumpWidget(const MaterialApp(home: DeviceAddPage()));
    await tester.pumpAndSettle();
    expect(find.text('Connect a computer'), findsOneWidget);
    expect(find.text('Add a Mac'), findsOneWidget);
    expect(find.text('Scan to connect'), findsOneWidget);
    await tester.drag(find.byType(ListView).first, const Offset(0, -900));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('create-pairing-offer')), findsOneWidget);
    expect(find.textContaining('192.168.0.63:19010'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('create-pairing-offer')));
    await tester.pumpAndSettle();
    expect(find.text('123456'), findsOneWidget);

    await tester.ensureVisible(find.byTooltip('Cancel code'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Cancel code'));
    await tester.pumpAndSettle();
    expect(find.text('123456'), findsNothing);
  });

  test('a super brain activity row stays visible without tool calls', () {
    expect(
        messageCarriesSuperBrain({'name': 'Super Brain · reviewing'}), isFalse);
    expect(
        messageCarriesSuperBrain({
          'name': 'Super Brain · multi-terminal · 2 rounds',
          'superBrain': {'phase': 'done', 'roundsUsed': 2},
        }),
        isTrue);
  });
  testWidgets('bot page rows render as a page card, not fallback text',
      (tester) async {
    const channel = MethodChannel('com.openmausbot.android/frontend');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'getChatAppDocument') {
        return <String, Object?>{
          'messageId': 'm-app',
          'rev': 3,
          'srcdoc': '<!doctype html><html><body><div id="scene">3D 像素</div>'
              '<script>document.title="ok"</script></body></html>',
          'csp': "default-src 'none'",
          'can': <String, Object?>{},
        };
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    var openedSplit = false;
    var openedTitle = '';
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SingleChildScrollView(
                child: AppMessageCard(
      messageId: 'm-app',
      threadId: 't-app',
      inlinePreview: false,
      app: const {
        'v': 1,
        'source': 'html',
        'title': '3D 像素 · 鹈鹕骑行',
        'doc': 'doc-1',
        'rev': 3,
        'bytes': 2048,
        'border': true,
      },
      fallbackText: '[App] 3D 像素 · 鹈鹕骑行 🌙 夜景 速度 14 km/h',
      onOpenExternal: (title, html, split) async {
        openedTitle = title;
        openedSplit = split;
      },
    )))));
    await tester.pumpAndSettle();
    expect(find.text('3D 像素 · 鹈鹕骑行'), findsOneWidget);
    expect(find.textContaining('[App]'), findsNothing);
    expect(find.byKey(const ValueKey('app-open')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('app-open')));
    await tester.pumpAndSettle();
    expect(openedTitle, '3D 像素 · 鹈鹕骑行');
    expect(openedSplit, isFalse);

    await tester.tap(find.byKey(const ValueKey('app-split')));
    await tester.pumpAndSettle();
    expect(openedSplit, isTrue);
  });

  testWidgets('bot page card falls back to text when the document is blocked',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: AppMessageCard(
      messageId: 'm-blocked',
      threadId: 't-app',
      inlinePreview: false,
      app: const {
        'v': 1,
        'source': 'html',
        'title': 'Too big',
        'doc': '',
        'rev': 0,
        'bytes': 0,
        'blocked': 'too-large',
      },
      fallbackText: 'The page was too large to store.',
      onOpenExternal: (_, __, ___) async {},
    ))));
    await tester.pumpAndSettle();
    expect(find.textContaining('too-large'), findsOneWidget);
    expect(find.textContaining('The page was too large'), findsOneWidget);
  });

  testWidgets('feature switch reverts when saveFeature fails', (tester) async {
    var shouldThrow = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'getActiveWorkspace':
          return <String, Object?>{'mode': 'local', 'label': 'This device'};
        case 'getFeatures':
          return <String, Object?>{
            'features': [
              {
                'key': 'deepSearch',
                'title': 'Deep Search',
                'subtitle': 'Search deeper across files',
                'enabled': false,
              },
            ],
            'superBrain': {'triggerMode': 'on_stuck', 'openingReply': false},
          };
        case 'saveFeature':
          if (shouldThrow) {
            throw PlatformException(code: 'save_failed', message: 'Save denied');
          }
          return <String, Object?>{'ok': false};
      }
      return null;
    });

    await tester.pumpWidget(const MaterialApp(home: FeaturesSettingsPage()));
    await tester.pumpAndSettle();

    final swFinder = find.byType(SwitchListTile).first;
    expect(tester.widget<SwitchListTile>(swFinder).value, isFalse);

    // Case 1: saveFeature returns {ok: false} -> switch reverts to false + snackbar
    await tester.tap(swFinder);
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(swFinder).value, isFalse);
    expect(find.text('Could not save the feature.'), findsOneWidget);

    await tester.pump(const Duration(seconds: 5));

    // Case 2: saveFeature throws PlatformException -> switch reverts to false + error message
    shouldThrow = true;
    await tester.tap(swFinder);
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(swFinder).value, isFalse);
    expect(find.text('Save denied'), findsOneWidget);
  });
}
