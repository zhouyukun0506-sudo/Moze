import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/core/moze_bridge.dart';
import 'package:openmausbot_flutter/main.dart'
    show FlutterDataPage, HelpAboutPage, HomeShell, WorkbenchPage;
import 'package:openmausbot_flutter/widgets/moze_startup.dart' show MozeWelcome;
import 'package:openmausbot_flutter/widgets/moze_whats_new.dart';

String _en(String en, String zh) => en;
String _zh(String en, String zh) => zh;

class _Host {
  bool showWelcome = false;
  bool storageUnavailable = false;
  bool community = false;
  String platform = 'android';
  bool workbenchOffline = false;
  Map<String, Object?> launch = const {};
  final Map<String, Map<String, Object?>> widgetState = {};
  final List<Map<String, Object?>> peers = [
    {'id': 'mac-1', 'label': 'Office', 'state': 'connected', 'online': true},
  ];
  List<Map<String, Object?>> needsYou = [];
  final List<String> calls = [];
  int welcomeCompleted = 0;

  Future<Object?> handle(MethodCall call) async {
    calls.add(call.method);
    final args = call.arguments is Map
        ? Map<String, Object?>.from(call.arguments as Map)
        : <String, Object?>{};
    switch (call.method) {
      case 'getLaunchTarget':
        return {
          'showWelcome': showWelcome,
          ...launch,
        };
      case 'completeWelcome':
        welcomeCompleted++;
        showWelcome = false;
        return true;
      case 'getWidgetState':
        if (storageUnavailable) return null;
        return Map<String, Object?>.from(
            widgetState[args['key']] ?? <String, Object?>{});
      case 'saveWidgetState':
        widgetState[args['key'] as String] =
            Map<String, Object?>.from(args['state'] as Map);
        return args['state'];
      case 'getAboutInfo':
        return {
          'appVersion': '0.5.6',
          'versionCode': 506,
          'android': '16',
          'sdk': 36,
          'serverVersion': '0.1.184',
          'harnessPhase': 'READY',
        };
      case 'getDiagnosticsPreview':
        return {
          'appVersion': '0.5.6',
          'buildNumber': 506,
          'platform': platform,
          'clientType': community ? 'community' : 'daily',
        };
      case 'getComputerConnections':
        return peers;
      case 'getPrimaryCore':
        return null;
      case 'getActiveWorkspace':
        return {'mode': 'local', 'id': null};
      case 'getAppearance':
        return {'mode': 'dark'};
      case 'getLanguage':
        return 'en';
      case 'getHomeSnapshot':
        return {
          'activeWorkspace': {'mode': 'local', 'id': null},
          'running': true,
          'threads': [],
          'bots': [
            {'id': 'bot-1', 'name': 'Helper', 'threadId': 't-1'}
          ],
        };
      case 'getSurfaceSnapshot':
        return {
          'activeWorkspace': {'mode': 'local', 'id': null},
          'needsYou': needsYou,
          'activity': [],
          'conversations': [],
          'unreadCount': 0,
          'error': null,
        };
      case 'mozeWorkbench':
        if (workbenchOffline) {
          throw PlatformException(code: 'workbench', message: 'offline');
        }
        return {'tasks': [], 'notices': [], 'reviews': []};
      case 'getChatSnapshot':
        return {
          'botId': args['botId'],
          'groupId': '',
          'threadId': args['threadId'] ?? 't-1',
          'threads': [],
          'messages': [],
          'busy': false,
        };
      default:
        return null;
    }
  }
}

Future<void> _flush(WidgetTester tester, {int frames = 10}) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _pumpHome(WidgetTester tester, _Host host) async {
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(mozeFrontendChannel, host.handle);
  addTearDown(() {
    messenger.setMockMethodCallHandler(mozeFrontendChannel, null);
    MozeSnapshotCache.shared.clearAll();
  });
  await tester.binding.setSurfaceSize(const Size(390, 840));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(MaterialApp(
    home: HomeShell(
      onThemeChanged: (_) {},
      appearanceMode: 'dark',
      language: 'en',
      onLanguageChanged: (_) {},
    ),
  ));
  await _flush(tester);
}

const _engineItem = MozeWhatsNewChange(
  id: 'local-engine',
  build: 506,
  icon: Icons.memory,
  target: MozeWhatsNewTarget.tasks,
  platforms: {MozeWhatsNewPlatform.android, MozeWhatsNewPlatform.macos},
  editions: {MozeWhatsNewEdition.daily, MozeWhatsNewEdition.community},
  requiresLocalEngine: true,
  titleEn: 'Local engine',
  titleZh: '本地引擎',
  bodyEn: 'Runs on this device',
  bodyZh: '在本机运行',
  actionEn: 'Open',
  actionZh: '打开',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  group('whats new selection (34)', () {
    test('build 506 selects at most three relevant changes per platform and edition', () {
      final androidPaired = mozeSelectWhatsNewChanges(
        build: 506,
        platform: MozeWhatsNewPlatform.android,
        edition: MozeWhatsNewEdition.daily,
        hasPairedDevice: true,
      );
      expect(androidPaired.map((c) => c.id).toList(),
          ['attention', 'task-recovery', 'handoff']);
      expect(androidPaired.every((c) => c.build == 506), isTrue);

      // Unpaired phone cannot use file handoff yet: only local features.
      final androidUnpaired = mozeSelectWhatsNewChanges(
        build: 506,
        platform: MozeWhatsNewPlatform.android,
        edition: MozeWhatsNewEdition.daily,
      );
      expect(androidUnpaired.map((c) => c.id).toList(),
          ['attention', 'task-recovery']);

      // Mac host only lists changes relevant to it.
      final mac = mozeSelectWhatsNewChanges(
        build: 506,
        platform: MozeWhatsNewPlatform.macos,
        edition: MozeWhatsNewEdition.daily,
        hasPairedDevice: true,
      );
      expect(mac.map((c) => c.id).toList(), ['attention', 'task-recovery']);

      // Older configured build has no 506 highlights.
      expect(
          mozeSelectWhatsNewChanges(
            build: 505,
            platform: MozeWhatsNewPlatform.android,
            edition: MozeWhatsNewEdition.daily,
            hasPairedDevice: true,
          ),
          isEmpty);
    });

    test('Community BYO never lists local engine items and the cap stays three', () {
      const catalog = [
        _engineItem,
        MozeWhatsNewChange(
          id: 'a',
          build: 506,
          icon: Icons.star,
          target: MozeWhatsNewTarget.attention,
          platforms: {MozeWhatsNewPlatform.android},
          editions: {
            MozeWhatsNewEdition.daily,
            MozeWhatsNewEdition.community
          },
          titleEn: 'A',
          titleZh: 'A',
          bodyEn: 'A',
          bodyZh: 'A',
          actionEn: 'Open',
          actionZh: '打开',
        ),
        MozeWhatsNewChange(
          id: 'b',
          build: 506,
          icon: Icons.star,
          target: MozeWhatsNewTarget.tasks,
          platforms: {MozeWhatsNewPlatform.android},
          editions: {
            MozeWhatsNewEdition.daily,
            MozeWhatsNewEdition.community
          },
          titleEn: 'B',
          titleZh: 'B',
          bodyEn: 'B',
          bodyZh: 'B',
          actionEn: 'Open',
          actionZh: '打开',
        ),
        MozeWhatsNewChange(
          id: 'c',
          build: 506,
          icon: Icons.star,
          target: MozeWhatsNewTarget.files,
          platforms: {MozeWhatsNewPlatform.android},
          editions: {
            MozeWhatsNewEdition.daily,
            MozeWhatsNewEdition.community
          },
          titleEn: 'C',
          titleZh: 'C',
          bodyEn: 'C',
          bodyZh: 'C',
          actionEn: 'Open',
          actionZh: '打开',
        ),
      ];
      final daily = mozeSelectWhatsNewChanges(
        build: 506,
        platform: MozeWhatsNewPlatform.android,
        edition: MozeWhatsNewEdition.daily,
        catalog: catalog,
      );
      expect(daily.map((c) => c.id).toList(), ['local-engine', 'a', 'b']);
      final community = mozeSelectWhatsNewChanges(
        build: 506,
        platform: MozeWhatsNewPlatform.android,
        edition: MozeWhatsNewEdition.community,
        catalog: catalog,
      );
      expect(community.map((c) => c.id).toList(), ['a', 'b', 'c']);
      expect(community.any((c) => c.requiresLocalEngine), isFalse);
      // Real catalog in Community: still capped and no engine item.
      final realCommunity = mozeSelectWhatsNewChanges(
        build: 506,
        platform: MozeWhatsNewPlatform.android,
        edition: MozeWhatsNewEdition.community,
        hasPairedDevice: true,
      );
      expect(realCommunity, hasLength(3));
      expect(realCommunity.any((c) => c.requiresLocalEngine), isFalse);
      final realMac = mozeSelectWhatsNewChanges(
        build: 506,
        platform: MozeWhatsNewPlatform.macos,
        edition: MozeWhatsNewEdition.community,
      );
      expect(realMac.map((c) => c.id).toList(), ['attention', 'task-recovery']);
    });

    test('context maps read platform and edition with safe fallbacks', () {
      final communityMac = mozeWhatsNewContextFromMaps(
        null,
        {'platform': 'macos', 'clientType': 'community'},
        fallbackPlatform: 'android',
      );
      expect(communityMac.platform, MozeWhatsNewPlatform.macos);
      expect(communityMac.edition, MozeWhatsNewEdition.community);
      expect(communityMac.build, 506);
      final fallback = mozeWhatsNewContextFromMaps(
        null,
        null,
        fallbackPlatform: 'android',
      );
      expect(fallback.platform, MozeWhatsNewPlatform.android);
      expect(fallback.edition, MozeWhatsNewEdition.daily);
    });

    test('auto-show only on upgrade from an older build with usable storage', () {
      const avail = MozeWhatsNewSeen(seenBuild: 0, storageAvailable: true);
      expect(
          mozeShouldAutoShowWhatsNew(seen: avail, currentBuild: 506), isTrue);
      expect(
          mozeShouldAutoShowWhatsNew(
              seen: const MozeWhatsNewSeen(
                  seenBuild: 505, storageAvailable: true),
              currentBuild: 506),
          isTrue);
      // Repeated launch after dismissal.
      expect(
          mozeShouldAutoShowWhatsNew(
              seen: const MozeWhatsNewSeen(
                  seenBuild: 506, storageAvailable: true),
              currentBuild: 506),
          isFalse);
      // Version rollback from a newer build never replays 506 highlights.
      expect(
          mozeShouldAutoShowWhatsNew(
              seen: const MozeWhatsNewSeen(
                  seenBuild: 507, storageAvailable: true),
              currentBuild: 506),
          isFalse);
      expect(
          mozeShouldAutoShowWhatsNew(
              seen: MozeWhatsNewSeen.unavailable, currentBuild: 506),
          isFalse);
    });

    test('seen state persists locally through widget state without private data', () async {
      const channel = MethodChannel('test/whats_new_seen');
      final state = <String, Map<String, Object?>>{};
      Object? reply;
      messenger.setMockMethodCallHandler(channel, (call) async {
        final args = call.arguments is Map
            ? Map<String, Object?>.from(call.arguments as Map)
            : <String, Object?>{};
        if (call.method == 'getWidgetState') {
          final raw = state[args['key']];
          return raw == null ? <String, Object?>{} : raw;
        }
        if (call.method == 'saveWidgetState') {
          state[args['key'] as String] =
              Map<String, Object?>.from(args['state'] as Map);
          return args['state'];
        }
        return reply;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final initial = await mozeLoadWhatsNewSeen(channel);
      expect(initial.storageAvailable, isTrue);
      expect(initial.seenBuild, 0);
      expect(
          mozeShouldAutoShowWhatsNew(seen: initial, currentBuild: 506), isTrue);
      await mozeSaveWhatsNewSeen(channel, build: 506);
      final saved = state[mozeWhatsNewStorageKey]!;
      expect(saved['seenBuild'], 506);
      expect(saved['seenVersion'], '0.5.6');
      final loaded = await mozeLoadWhatsNewSeen(channel);
      expect(loaded.seenBuild, 506);
      expect(
          mozeShouldAutoShowWhatsNew(seen: loaded, currentBuild: 506), isFalse);
      // A channel without local state is treated as unavailable.
      messenger.setMockMethodCallHandler(channel, (call) async => null);
      expect((await mozeLoadWhatsNewSeen(channel)).storageAvailable, isFalse);
    });

    test('full five-proof wording and Chinese names stay readable', () {
      final changes = mozeSelectWhatsNewChanges(
        build: 506,
        platform: MozeWhatsNewPlatform.android,
        edition: MozeWhatsNewEdition.daily,
        hasPairedDevice: true,
      );
      expect(changes.first.title(zh: true), '先看需要你处理的事');
      expect(changes.first.title(zh: false), 'See what needs you first');
      expect(changes[1].action(zh: true), '打开任务中心');
    });
  });

  group('whats new widgets (34)', () {
    testWidgets('dialog lists at most three changes, is dismissible and returns picked change', (tester) async {
      final changes = mozeSelectWhatsNewChanges(
        build: 506,
        platform: MozeWhatsNewPlatform.android,
        edition: MozeWhatsNewEdition.daily,
        hasPairedDevice: true,
      );
      MozeWhatsNewChange? picked;
      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (context) => Center(
            child: FilledButton(
              key: const ValueKey('open-dialog'),
              onPressed: () async {
                picked = await showDialog<MozeWhatsNewChange>(
                  context: context,
                  builder: (_) => MozeWhatsNewDialog(changes: changes, text: _en),
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      ));
      await tester.tap(find.byKey(const ValueKey('open-dialog')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('whats-new-dialog')), findsOneWidget);
      expect(find.text("What's new in Moze 0.5.6"), findsOneWidget);
      expect(find.text('See what needs you first'), findsOneWidget);
      expect(find.text('Find the failed step and recover safely'), findsOneWidget);
      expect(find.text('Switch workspaces and find file handoffs'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('whats-new-dismiss')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('whats-new-dialog')), findsNothing);
      expect(picked, isNull);

      await tester.tap(find.byKey(const ValueKey('open-dialog')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(
          find.byKey(const ValueKey('whats-new-open-task-recovery')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('whats-new-open-task-recovery')));
      await tester.pumpAndSettle();
      expect(picked?.target, MozeWhatsNewTarget.tasks);
      expect(tester.takeException(), isNull);
    });

    testWidgets('dialog and page handle 320dp at 200% text in Chinese', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 640);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final changes = mozeSelectWhatsNewChanges(
        build: 506,
        platform: MozeWhatsNewPlatform.android,
        edition: MozeWhatsNewEdition.daily,
        hasPairedDevice: true,
      );
      await tester.pumpWidget(MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(
              textScaler: TextScaler.linear(2), disableAnimations: true),
          child: MozeWhatsNewDialog(changes: changes, text: _zh),
        ),
      ));
      expect(find.text('Moze 0.5.6 新功能'), findsOneWidget);
      expect(find.text('先看需要你处理的事'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(
              textScaler: TextScaler.linear(2), disableAnimations: true),
          child: MozeWhatsNewPage(changes: changes, text: _zh),
        ),
      ));
      expect(find.text('Moze 0.5.6 新功能'), findsOneWidget);
      expect(find.byKey(const ValueKey('whats-new-page-open-attention')), findsOneWidget);
      expect(tester.takeException(), isNull);
      // Empty page (e.g. older build) states honestly there is nothing new.
      await tester.pumpWidget(MaterialApp(
        home: MozeWhatsNewPage(changes: const [], text: _en),
      ));
      expect(find.textContaining('No upgrade highlights'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('page pops the picked real target', (tester) async {
      final changes = mozeSelectWhatsNewChanges(
        build: 506,
        platform: MozeWhatsNewPlatform.android,
        edition: MozeWhatsNewEdition.daily,
        hasPairedDevice: true,
      );
      MozeWhatsNewTarget? picked;
      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (context) => Center(
            child: FilledButton(
              key: const ValueKey('open-page'),
              onPressed: () async {
                picked = await Navigator.of(context).push<MozeWhatsNewTarget>(
                  MaterialPageRoute(
                      builder: (_) => MozeWhatsNewPage(changes: changes)),
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      ));
      await tester.tap(find.byKey(const ValueKey('open-page')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('whats-new-page-open-handoff')));
      await tester.pumpAndSettle();
      expect(picked, MozeWhatsNewTarget.files);
    });
  });

  group('HelpAboutPage re-view (34)', () {
    testWidgets('whats new is re-viewable from Help/About and opens the real page', (tester) async {
      final host = _Host()
        ..widgetState[mozeWhatsNewStorageKey] = {'v': 1, 'seenBuild': 506};
      messenger.setMockMethodCallHandler(mozeFrontendChannel, host.handle);
      addTearDown(() {
        messenger.setMockMethodCallHandler(mozeFrontendChannel, null);
        MozeSnapshotCache.shared.clearAll();
      });
      await tester.binding.setSurfaceSize(const Size(390, 840));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final opened = <MozeWhatsNewTarget>[];
      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: FilledButton(
                key: const ValueKey('open-help'),
                onPressed: () => Navigator.of(context).push<void>(
                  MaterialPageRoute(
                    builder: (_) => HelpAboutPage(
                      onOpenWhatsNewChange: (target) async => opened.add(target),
                    ),
                  ),
                ),
                child: const Text('help'),
              ),
            ),
          ),
        ),
      ));
      await tester.tap(find.byKey(const ValueKey('open-help')));
      await _flush(tester, frames: 6);
      final row = find.text('What’s new in Moze 0.5.6');
      await tester.scrollUntilVisible(row, 200,
          scrollable: find.byType(Scrollable).first);
      await tester.pumpAndSettle();
      expect(row, findsOneWidget);
      await tester.tap(row);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('whats-new-page-open-attention')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('whats-new-page-open-attention')));
      await tester.pumpAndSettle();
      expect(opened, [MozeWhatsNewTarget.attention]);
      expect(find.byType(HelpAboutPage), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('HomeShell upgrade flow (34)', () {
    testWidgets('upgrade from 505 shows relevant 506 dialog once, dismissal persists, and change opens a real page', (tester) async {
      final host = _Host();
      // Seed an approval so the attention page has real content after the jump.
      host.needsYou = [
        {
          'id': 'ask-1',
          'kind': 'approval',
          'botId': 'bot-1',
          'threadId': 't-1',
          'fromName': 'Helper',
          'capability': 'Shell command',
          'scope': 'Run tests',
          'text': 'Run tests?',
          'at': DateTime(2026, 12, 18, 10).millisecondsSinceEpoch,
          'unread': true,
          'expiresAt': DateTime(2026, 12, 19).millisecondsSinceEpoch,
        }
      ];
      await _pumpHome(tester, host);
      expect(find.byKey(const ValueKey('whats-new-dialog')), findsOneWidget);
      expect(find.text("What's new in Moze 0.5.6"), findsOneWidget);
      expect(find.text('Switch workspaces and find file handoffs'), findsOneWidget);
      expect(find.byType(MozeWelcome), findsNothing);

      // Dismiss: seen build is stored locally and the dialog closes.
      await tester.tap(find.byKey(const ValueKey('whats-new-dismiss')));
      await _flush(tester, frames: 8);
      expect(find.byKey(const ValueKey('whats-new-dialog')), findsNothing);
      expect(host.widgetState[mozeWhatsNewStorageKey]?['seenBuild'], 506);

      // Repeated launch: no dialog, no welcome.
      await tester.pumpWidget(const SizedBox());
      await _flush(tester, frames: 4);
      await tester.pumpWidget(MaterialApp(
        home: HomeShell(
          key: UniqueKey(),
          onThemeChanged: (_) {},
          appearanceMode: 'dark',
          language: 'en',
          onLanguageChanged: (_) {},
        ),
      ));
      await _flush(tester);
      expect(find.byKey(const ValueKey('whats-new-dialog')), findsNothing);
      expect(find.byType(MozeWelcome), findsNothing);

      // Simulate a rollback from a newer build: stored seenBuild 507 > 506.
      host.widgetState[mozeWhatsNewStorageKey] = {'v': 1, 'seenBuild': 507};
      await tester.pumpWidget(const SizedBox());
      await _flush(tester, frames: 4);
      await tester.pumpWidget(MaterialApp(
        home: HomeShell(
          key: UniqueKey(),
          onThemeChanged: (_) {},
          appearanceMode: 'dark',
          language: 'en',
          onLanguageChanged: (_) {},
        ),
      ));
      await _flush(tester);
      expect(find.byKey(const ValueKey('whats-new-dialog')), findsNothing);
      expect(host.widgetState[mozeWhatsNewStorageKey]?['seenBuild'], 507);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('tapping a change opens the real related page and still marks seen', (tester) async {
      final host = _Host();
      host.needsYou = [
        {
          'id': 'ask-1',
          'kind': 'approval',
          'botId': 'bot-1',
          'threadId': 't-1',
          'fromName': 'Helper',
          'at': DateTime(2026, 12, 18, 10).millisecondsSinceEpoch,
        }
      ];
      await _pumpHome(tester, host);
      expect(find.byKey(const ValueKey('whats-new-open-attention')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('whats-new-open-attention')));
      await _flush(tester, frames: 12);
      expect(find.byKey(const ValueKey('whats-new-dialog')), findsNothing);
      expect(host.widgetState[mozeWhatsNewStorageKey]?['seenBuild'], 506);
      // The needs me filter of the conversation list is now showing the approval.
      expect(find.text('Approval needed'), findsOneWidget);
      expect(find.textContaining('Requester: Helper'), findsOneWidget);
      expect(find.byKey(const ValueKey('attention-entry')), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('tapping task change opens task center', (tester) async {
      final host = _Host();
      await _pumpHome(tester, host);
      final taskButton =
          find.byKey(const ValueKey('whats-new-open-task-recovery'));
      await tester.ensureVisible(taskButton);
      await tester.pumpAndSettle();
      await tester.tap(taskButton);
      await _flush(tester, frames: 12);
      expect(find.byType(WorkbenchPage), findsOneWidget);
      expect(find.byKey(const ValueKey('whats-new-dialog')), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('tapping handoff change opens the real files page', (tester) async {
      final host = _Host();
      await _pumpHome(tester, host);
      final button = find.byKey(const ValueKey('whats-new-open-handoff'));
      await tester.ensureVisible(button);
      await tester.pumpAndSettle();
      await tester.tap(button);
      await _flush(tester, frames: 12);
      expect(find.byType(FlutterDataPage), findsOneWidget);
      expect(find.byKey(const ValueKey('whats-new-dialog')), findsNothing);
      expect(host.widgetState[mozeWhatsNewStorageKey]?['seenBuild'], 506);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('fresh install sees welcome only, marks seen, and never replays what is new', (tester) async {
      final host = _Host()..showWelcome = true;
      await _pumpHome(tester, host);
      expect(find.byType(MozeWelcome), findsOneWidget);
      expect(find.byKey(const ValueKey('whats-new-dialog')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('welcome-skip')));
      await _flush(tester, frames: 10);
      expect(find.byType(MozeWelcome), findsNothing);
      expect(find.byKey(const ValueKey('whats-new-dialog')), findsNothing);
      expect(host.welcomeCompleted, 1);
      expect(host.widgetState[mozeWhatsNewStorageKey]?['seenBuild'], 506);

      // Next launch: welcomePending is false, state already seen -> no dialog.
      await tester.pumpWidget(const SizedBox());
      await _flush(tester, frames: 4);
      await tester.pumpWidget(MaterialApp(
        home: HomeShell(
          key: UniqueKey(),
          onThemeChanged: (_) {},
          appearanceMode: 'dark',
          language: 'en',
          onLanguageChanged: (_) {},
        ),
      ));
      await _flush(tester);
      expect(find.byType(MozeWelcome), findsNothing);
      expect(find.byKey(const ValueKey('whats-new-dialog')), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('fresh install opened from an explicit route marks seen without welcome', (tester) async {
      final host = _Host()
        ..showWelcome = true
        ..launch = const {'page': 'appearance'};
      await _pumpHome(tester, host);
      expect(find.byType(MozeWelcome), findsNothing);
      expect(find.byKey(const ValueKey('whats-new-dialog')), findsNothing);
      expect(host.welcomeCompleted, 1);
      expect(host.widgetState[mozeWhatsNewStorageKey]?['seenBuild'], 506);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('Mac host lists only changes relevant to the Mac host', (tester) async {
      final host = _Host()..platform = 'macos';
      await _pumpHome(tester, host);
      expect(find.byKey(const ValueKey('whats-new-dialog')), findsOneWidget);
      expect(find.text('See what needs you first'), findsOneWidget);
      expect(find.text('Find the failed step and recover safely'), findsOneWidget);
      expect(find.text('Switch workspaces and find file handoffs'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('unpaired phone lists only locally usable changes', (tester) async {
      final host = _Host()..peers.clear();
      await _pumpHome(tester, host);
      expect(find.byKey(const ValueKey('whats-new-dialog')), findsOneWidget);
      expect(find.text('See what needs you first'), findsOneWidget);
      expect(find.text('Find the failed step and recover safely'), findsOneWidget);
      expect(find.text('Switch workspaces and find file handoffs'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('community BYO hides local engine items and missing storage never auto-shows', (tester) async {
      final host = _Host()..community = true;
      await _pumpHome(tester, host);
      expect(find.byKey(const ValueKey('whats-new-dialog')), findsOneWidget);
      expect(find.textContaining('Local engine'), findsNothing);
      expect(find.text('See what needs you first'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());

      final noStorage = _Host()..storageUnavailable = true;
      await _pumpHome(tester, noStorage);
      expect(find.byKey(const ValueKey('whats-new-dialog')), findsNothing);
      expect(find.byType(MozeWelcome), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });
  });
}
