import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/computer_workspace_page.dart';
import 'package:openmausbot_flutter/main.dart'
    show FloatingDock, FlutterChatPage, FlutterIuiCard, HomeShell;
import 'package:openmausbot_flutter/remote_desktop_page.dart';
import 'package:openmausbot_flutter/workspace_desktop_shell.dart';

void main() {
  const channel = MethodChannel('com.openmausbot.android/frontend');

  Future<void> pumpPage(
    WidgetTester tester,
    Future<Object?> Function(MethodCall) handler,
  ) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, handler);
    await tester.pumpWidget(MaterialApp(
      home: const ComputerWorkspacePage(
        computer: {
          'id': 'paired-1',
          'label': 'Moze Mac',
          'address': 'http://192.168.0.63:19010',
          'state': 'connected',
          'online': true,
        },
      ),
    ));
    await tester.pumpAndSettle();
  }

  tearDown(() {
    TestWidgetsFlutterBinding.ensureInitialized()
        .defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  Map<String, Object?> snapshot() => {
        'state': 'connected',
        'id': 'paired-1',
        'label': 'Moze Mac',
        'address': 'http://192.168.0.63:19010',
        'serverName': 'Moze Mac',
        'version': '0.1.197+mac.1',
        'harness': {'pid': 1234, 'version': '0.1.197+mac.1', 'box': 'off'},
        'bots': [
          {
            'id': 'bot-1',
            'name': 'MausBot',
            'threadCount': 2,
            'lastThreadTitle': '真实会话',
            'unread': false,
            'busy': false,
          }
        ],
        'threads': [],
        'engines': [],
        'engineCount': 2,
        'readyEngines': 1,
        'botCount': 1,
        'threadCount': 2,
        'unreadCount': 0,
        'busy': false,
        'desktop': {
          'available': true,
          'running': true,
          'screenRecording': true,
          'accessibility': true,
          'width': 1470,
          'height': 956,
        },
        'latencyMs': 21,
        'readAt': 1796909000000,
      };

  testWidgets('reads the paired Mac workspace and shows its real state',
      (tester) async {
    final calls = <MethodCall>[];
    await pumpPage(tester, (call) async {
      calls.add(call);
      return switch (call.method) {
        'getComputerWorkspace' => snapshot(),
        'getRemoteControlState' => {'supported': true, 'installed': true},
        'getComputerDesktopState' =>
          {'available': true, 'running': true, 'screenRecording': true, 'accessibility': true},
        _ => null,
      };
    });
    expect(
        calls.where((call) => call.method == 'getComputerWorkspace').single.arguments,
        {'id': 'paired-1'});
    expect(find.text('Moze Mac · Mac workspace'), findsOneWidget);
    expect(find.text('MausBot'), findsWidgets);
    expect(find.text('2'), findsWidgets);
    await tester.drag(find.byType(ListView).first, const Offset(0, -700));
    await tester.pumpAndSettle();
    expect(find.text('Open the Mac desktop'), findsOneWidget);
    expect(find.textContaining('1470 × 956'), findsOneWidget);
  });

  testWidgets('creates and then undoes the check conversation on the Mac',
      (tester) async {
    final calls = <MethodCall>[];
    await pumpPage(tester, (call) async {
      calls.add(call);
      return switch (call.method) {
        'getComputerWorkspace' => snapshot(),
        'getRemoteControlState' => {'supported': true, 'installed': true},
        'runComputerCheck' => {
            'ok': true,
            'botId': 'bot-1',
            'botName': 'MausBot',
            'threadId': 'thread-check-1',
            'title': 'Moze 手机验收',
            'createdAt': 1796909100000,
            'verified': true,
          },
        'undoComputerCheck' => {
            'ok': true,
            'deleted': true,
            'verifiedGone': true,
            'botId': 'bot-1',
            'threadId': 'thread-check-1',
          },
        _ => null,
      };
    });
    await tester.drag(find.byType(ListView).first, const Offset(0, -600));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('computer-diagnostics-tile')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('run-computer-check')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('run-computer-check')));
    await tester.pumpAndSettle();
    final run = calls.firstWhere((call) => call.method == 'runComputerCheck');
    expect(run.arguments, {'id': 'paired-1', 'botId': 'bot-1', 'title': ''});
    expect(find.textContaining('The Mac answered: conversation created'), findsOneWidget);
    expect(find.textContaining('thread-check-1'), findsOneWidget);

    await tester.ensureVisible(find.byKey(const ValueKey('undo-computer-check')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('undo-computer-check')));
    await tester.pumpAndSettle();
    final undo = calls.firstWhere((call) => call.method == 'undoComputerCheck');
    expect(undo.arguments,
        {'id': 'paired-1', 'botId': 'bot-1', 'threadId': 'thread-check-1'});
    expect(find.textContaining('Deleted and confirmed gone'), findsOneWidget);
  });

  testWidgets('shows the exact revoke reason next to the entry', (tester) async {
    await pumpPage(tester, (call) async {
      if (call.method == 'getComputerWorkspace') {
        throw PlatformException(
            code: 'computer_revoked',
            message: '配对已在 Mac 上撤销，请在 Mac 设备页移除后重新扫码。');
      }
      return switch (call.method) {
        'getRemoteControlState' => {'supported': true, 'installed': true},
        _ => null,
      };
    });
    expect(find.text('Pairing was revoked on the Mac'), findsOneWidget);
    expect(find.textContaining('配对已在 Mac 上撤销'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
  });

  testWidgets('opens a Mac thread and sends a continuation prompt',
      (tester) async {
    final calls = <MethodCall>[];
    final snap = snapshot();
    snap['threads'] = [
      {
        'botId': 'bot-1',
        'botName': 'MausBot',
        'threadId': 'thread-mac-9',
        'title': 'Mac Build Check',
        'unread': false,
        'busy': false,
        'updatedAt': 1796909200000,
      }
    ];
    final messages = <Map<String, Object?>>[
      {
        'id': 'm1',
        'role': 'assistant',
        'kind': 'text',
        'text': 'Build ready on Mac.',
        'at': 1796909200000,
        'senderName': 'MausBot',
      }
    ];
    await pumpPage(tester, (call) async {
      calls.add(call);
      if (call.method == 'getComputerWorkspace') return snap;
      if (call.method == 'getComputerThreadMessages') {
        return {'threadId': 'thread-mac-9', 'hasMore': false, 'messages': messages};
      }
      if (call.method == 'sendComputerThreadMessage') {
        final args = Map<String, Object?>.from(call.arguments as Map);
        messages.add({
          'id': 'm2',
          'role': 'user',
          'kind': 'text',
          'text': args['text'],
          'at': 1796909210000,
          'senderName': '',
        });
        return {'ok': true, 'messageId': 'm2', 'queued': false};
      }
      return null;
    });

    await tester.tap(find.byKey(const ValueKey('mac-thread-thread-mac-9')));
    await tester.pumpAndSettle();
    expect(find.text('Build ready on Mac.'), findsOneWidget);

    await tester.enterText(
        find.byKey(const ValueKey('remote-mac-composer')), 'Run tests on Mac');
    await tester.tap(find.byKey(const ValueKey('remote-mac-send')));
    await tester.pumpAndSettle();

    final sent =
        calls.firstWhere((call) => call.method == 'sendComputerThreadMessage');
    expect(sent.arguments, {
      'id': 'paired-1',
      'botId': 'bot-1',
      'threadId': 'thread-mac-9',
      'text': 'Run tests on Mac',
    });
    expect(find.text('Run tests on Mac'), findsOneWidget);
  });

  testWidgets(
      'HomeShell uses desktop sidebar on wide viewport, embeds chat with IUI, opens command palette, and switches to paired Mac',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1160, 760);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final messenger = tester.binding.defaultBinaryMessenger;
    String? pressedRef;
    Map<String, Object?> selected = {'mode': 'local', 'workspaceEpoch': 0};
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'setActiveWorkspace') {
        expect((call.arguments as Map)['id'], 'paired-1');
        selected = {'mode': 'mac', 'id': 'paired-1', 'label': 'Moze Mac', 'workspaceEpoch': 2};
        return selected;
      }
      final onMac = selected['mode'] == 'mac';
      return switch (call.method) {
        'getActiveWorkspace' => selected,
        'getHomeSnapshot' => <String, Object?>{
            'activeWorkspace': selected,
            'running': true,
            'bots': [
              {
                'id': onMac ? 'mac-bot' : 'bot-1',
                'name': 'MausBot',
                'threadId': onMac ? 'thread-mac' : 'thread-local-1',
              }
            ],
            'threads': [
              {
                'botId': onMac ? 'mac-bot' : 'bot-1',
                'botName': 'MausBot',
                'threadId': onMac ? 'thread-mac' : 'thread-local-1',
                'title': 'Check IUI layout',
              }
            ],
          },
        'getChatSnapshot' => <String, Object?>{
            'bot': {'id': 'bot-1', 'name': 'MausBot'},
            'title': 'Check IUI layout',
            'threadId': 'thread-local-1',
            'threads': [
              {'threadId': 'thread-local-1', 'title': 'Check IUI layout'},
            ],
            'messages': [
              {
                'id': 'msg-iui-1',
                'role': 'bot',
                'kind': 'text',
                'text':
                    'Here is an interactive summary:\n```intelligence-ui\n{"type":"Card","title":"Deploy Status","confirm":{"label":"Confirm deploy"}}\n```',
              },
            ],
          },
        'pressChatWidget' => () {
            pressedRef = (call.arguments as Map?)?['ref'] as String?;
            return null;
          }(),
        'getComputerConnections' => [
            {
              'id': 'paired-1',
              'label': 'Moze Mac',
              'address': 'https://192.168.1.43:19010',
              'state': 'connected',
              'online': true,
              'tls': true,
            }
          ],
        'getComputerWorkspace' => snapshot(),
        _ => null,
      };
    });

    await tester.pumpWidget(MaterialApp(
      home: HomeShell(
        onThemeChanged: (_) {},
        appearanceMode: 'dark',
        language: 'en',
        onLanguageChanged: (_) {},
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.byType(MozeDesktopSidebar), findsOneWidget);
    expect(find.byType(FloatingDock), findsNothing);

    // Clicking a bot in sidebar embeds FlutterChatPage without covering sidebar,
    // and Intelligence UI cards render and stay interactive inside embedded chat.
    await tester.tap(find.byKey(const ValueKey('sidebar-bot-bot-1')));
    await tester.pumpAndSettle();

    expect(find.byType(MozeDesktopSidebar), findsOneWidget);
    expect(find.byType(FlutterChatPage), findsOneWidget);
    expect(find.byType(FlutterIuiCard), findsOneWidget);
    expect(find.text('Deploy Status'), findsWidgets);
    expect(find.text('Confirm deploy'), findsOneWidget);
    await tester.tap(find.text('Confirm deploy'));
    await tester.pumpAndSettle();
    expect(pressedRef, 'confirm');

    // Command palette opens and navigates cleanly.
    await tester.tap(find.byKey(const ValueKey('desktop-command-palette-btn')));
    await tester.pumpAndSettle();
    expect(find.byType(MozeCommandPaletteDialog), findsOneWidget);
    await tester.enterText(
        find.byKey(const ValueKey('command-palette-input')), 'Devices');
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(
      of: find.byType(MozeCommandPaletteDialog),
      matching: find.text('Devices & Pairing'),
    ));
    await tester.pumpAndSettle();
    // Dismiss DeviceAddPage pushed from command palette back to HomeShell.
    await tester.tap(find.byType(BackButton).first);
    await tester.pumpAndSettle();

    // Workspace switcher in desktop sidebar embeds paired Mac workspace.
    await tester.tap(find.byKey(const ValueKey('desktop-workspace-switcher')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Moze Mac'));
    await tester.pumpAndSettle();

    expect(find.text('MausBot'), findsWidgets);
    expect(selected['id'], 'paired-1');
    expect(find.byKey(const ValueKey('sidebar-bot-mac-bot')), findsOneWidget);
    expect(find.byKey(const ValueKey('sidebar-bot-bot-1')), findsNothing);
  });

  testWidgets(
      'RemoteMacThreadPage renders custom markdown and toggles split Mac desktop',
      (tester) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel,
        (call) async {
      return switch (call.method) {
        'getComputerThreadMessages' => {
            'threadId': 'thread-mac-9',
            'hasMore': false,
            'messages': [
              {
                'id': 'm1',
                'role': 'assistant',
                'kind': 'text',
                'text': '**Mac ready**',
                'at': 1796909200000,
                'senderName': 'MausBot',
              }
            ],
          },
        'getComputerDesktopInfo' => {
            'available': true,
            'running': true,
            'screenRecording': true,
            'accessibility': true,
            'width': 1470,
            'height': 956,
          },
        _ => null,
      };
    });

    await tester.pumpWidget(MaterialApp(
      home: RemoteMacThreadPage(
        computer: const {'id': 'paired-1', 'label': 'Moze Mac'},
        botId: 'bot-1',
        botName: 'MausBot',
        threadId: 'thread-mac-9',
        title: 'Mac Thread',
        renderMarkdown: (text) => Text('MD:$text'),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.text('MD:**Mac ready**'), findsOneWidget);
    expect(find.byType(RemoteDesktopPage), findsNothing);

    await tester.tap(find.byKey(const ValueKey('remote-mac-split-desktop')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.byType(RemoteDesktopPage), findsOneWidget);
    expect(find.byKey(const ValueKey('mac-desktop-surface')), findsOneWidget);
  });

  testWidgets('home desktop is one explicit tap on the displayed ID and never switches workspace', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390,844);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var target = 'a';
    var changed = 0;
    final viewed = <Object?>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel,(call) async {
      switch (call.method) {
        case 'getHomeSnapshot': return {'running':true,'activeWorkspace':{'mode':'local'},'bots':[]};
        case 'getActiveWorkspace': return {'mode':'local'};
        case 'getComputerConnections': return [{'id':target,'label':'Mac','online':true}];
        case 'setActiveWorkspace': changed++; return null;
        case 'getComputerDesktopInfo': viewed.add((call.arguments as Map)['id']);return {'running':false};
        default: return null;
      }
    });
    addTearDown(()=>messenger.setMockMethodCallHandler(channel,null));
    await tester.pumpWidget(MaterialApp(home:HomeShell(onThemeChanged:(_){},appearanceMode:'dark',
        language:'en',onLanguageChanged:(_){})));
    await tester.pumpAndSettle();
    final shortcut = find.byKey(const ValueKey('home-remote-control'));
    expect(shortcut.hitTestable(),findsOneWidget);
    expect(viewed,isEmpty);
    target='b';
    await tester.tap(shortcut);await tester.pumpAndSettle();
    expect(viewed,isEmpty);
    target='a';
    await tester.tap(shortcut);await tester.pumpAndSettle();
    expect(viewed,['a']);
    expect(changed,0);
    expect(find.byType(RemoteDesktopPage),findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'HomeShell switches to Mac active brain, renders banner and Mac IUI card',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(412, 915);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final messenger = tester.binding.defaultBinaryMessenger;
    String? activeId;
    final switchedTo = <String?>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'getComputerConnections':
          return [
            {
              'id': 'paired-1',
              'label': 'Studio Mac',
              'address': 'https://192.168.1.43:19010',
              'state': 'connected',
              'online': true,
              'tls': true,
            },
            {'id':'off-2','label':'Sleeping Mac','online':false,'state':'offline'},
          ];
        case 'getComputerWorkspace':
          return {'id':'off-2','state':'offline','bots':[],'threads':[]};
        case 'setActiveWorkspace':
          activeId = (call.arguments as Map?)?['id'] as String?;
          switchedTo.add(activeId);
          return activeId == null
              ? {'id': null, 'mode': 'local', 'label': 'This device'}
              : {'id': activeId, 'mode': 'mac', 'label': 'Studio Mac'};
        case 'getHomeSnapshot':
          return {
            'running': true,
            'activeWorkspace': activeId == null
                ? {'id': null, 'mode': 'local', 'label': 'This device'}
                : {'id': activeId, 'mode': 'mac', 'label': 'Studio Mac'},
            'bots': [
              if (activeId == null)
                {
                  'id': 'local-bot',
                  'name': 'Phone Assistant',
                  'subtitle': 'Local workspace',
                  'threadId': 'th-local',
                }
              else
                {
                  'id': 'mac-bot',
                  'name': 'Mac Engineer',
                  'subtitle': 'Running on Mac',
                  'threadId': 'th-mac',
                  'working': true,
                },
            ],
            'threads': const [],
            'engines': 1,
          };
        default:
          return null;
      }
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    await tester.pumpWidget(MaterialApp(
      home: HomeShell(
        onThemeChanged: (_) {},
        appearanceMode: 'dark',
        language: 'en',
        onLanguageChanged: (_) {},
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.text('Phone Assistant'), findsOneWidget);
    expect(find.byKey(const ValueKey('active-brain-banner')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('workspace-switcher')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sleeping Mac'));
    await tester.pumpAndSettle();
    expect(switchedTo,isEmpty);
    expect(find.byType(ComputerWorkspacePage),findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('workspace-switcher')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Studio Mac'));
    await tester.pumpAndSettle();

    expect(switchedTo, ['paired-1']);
    expect(find.byKey(const ValueKey('active-brain-banner')), findsOneWidget);
    expect(find.text('Mac Engineer'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('active-brain-switch-local')));
    await tester.pumpAndSettle();
    expect(switchedTo, ['paired-1', null]);
    expect(find.text('Phone Assistant'), findsOneWidget);
  });

  testWidgets('RemoteMacThreadPage renders Intelligence UI fences inline',
      (tester) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel,
        (call) async {
      return switch (call.method) {
        'getComputerThreadMessages' => {
            'threadId': 'thread-iui',
            'hasMore': false,
            'messages': [
              {
                'id': 'm-iui',
                'role': 'bot',
                'kind': 'text',
                'text':
                    'Check card:\n```intelligence-ui\n{"kind":"actions","title":"Mac Actions","actions":[{"label":"Run Build","prompt":"run build"}]}\n```',
                'at': 1796909200000,
                'senderName': 'Mac Bot',
              }
            ],
          },
        _ => null,
      };
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null));

    await tester.pumpWidget(const MaterialApp(
      home: RemoteMacThreadPage(
        computer: {'id': 'paired-1', 'label': 'Studio Mac'},
        botId: 'bot-1',
        botName: 'Mac Bot',
        threadId: 'thread-iui',
        title: 'Mac Thread',
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.byType(FlutterIuiCard), findsOneWidget);
    expect(find.text('Mac Actions'), findsOneWidget);
    expect(find.text('Run Build'), findsOneWidget);
  });
}
