import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/main.dart'
    show FlutterChatPage, mozeFlushDesktopEditor;
import 'package:openmausbot_flutter/widgets/moze_desktop_tools.dart';

const _front = MethodChannel('com.openmausbot.android/frontend');
const _desk = MethodChannel('app.moze.macos/productivity');
const _grant = '8cb253c0-b1ae-468a-bb70-bfdfc232cc8f';
const _ticket = '09cbbcc8-fad9-492d-af55-07f0fd45188d';
const _rows = <Map<String, Object?>>[
  {'botId': 'bot', 'threadId': 'first', 'title': 'Design notes', 'busy': true},
  {'botId': 'bot', 'threadId': 'second', 'title': 'Review', 'busy': false}
];

Map<String, Object?> _lease({bool connected = true}) => {
      'v': 1,
      'deviceId': 'phone',
      'grantId': _grant,
      'connected': connected,
      'scopes': ['terminal', 'chat'],
      'delegated': true,
      'expiresAt': DateTime.now().millisecondsSinceEpoch + 3600000,
    };

MozeDeskTarget _chat(String id) => MozeDeskTarget.local(
    botId: 'bot', groupId: null, threadId: id, threads: _rows)!;

class _Native {
  final desktopCalls = <Map>[];
  final relayCalls = <Map>[];
  final drafts = <String, String>{};
  final registry = <String>[];
  bool revoked = false, badReply = false, failedSave = false;
  String content = 'let x = 2;';
  int visits = 0;

  Future<Object?> onFront(MethodCall call) async {
    final args = call.arguments as Map? ?? const {};
    switch (call.method) {
      case 'getActiveWorkspace':
        return {'mode': 'local'};
      case 'getChatDraft':
        return drafts[args['threadId']] ?? '';
      case 'saveChatDraft':
        if (!failedSave) {
          drafts[args['threadId'] as String] = args['text'] as String;
        }
        return null;
      case 'getChatAttachmentsDraft':
        return [];
      case 'getPrimaryCore':
        return {'version': 1, 'mode': 'computerFirst'};
      case 'getChatSnapshot':
        return {
          'ownerName': 'Demo',
          'botId': 'bot',
          'threadId': args['threadId'],
          'groupId': '',
          'threads': _rows,
          'messages': [
            {
              'id': 'm1',
              'text': 'Body for ${args["threadId"]}',
              'role': 'assistant'
            }
          ],
          'busy': false,
        };
      case 'getPhoneAccessState':
        return {
          'supported': true,
          'enabled': true,
          'tls': true,
          'devicesUnreadable': false,
          'pairedPhones': [
            {'id': 'phone', 'name': 'Example', 'connected': true}
          ]
        };
      case 'getPhoneRelayState':
        visits++;
        return _lease(connected: !revoked || visits < 2);
      case 'requestPhoneRelay':
        relayCalls.add(args);
        return {'v': 1, 'id': _ticket};
      case 'readPhoneRelay':
        return {
          'v': 1,
          'status': 'ok',
          'body': {
            'sessions': [
              {'id': badReply ? 'different' : 'term-one', 'label': 'PTY'}
            ],
            'text': 'bounded output'
          }
        };
      default:
        return null;
    }
  }

  Future<Object?> onDesk(MethodCall call) async {
    expect(call.method, 'desktopCommand');
    final args = call.arguments as Map;
    desktopCalls.add(args);
    switch (args['action']) {
      case 'windows':
        return registry;
      case 'open':
        registry.add(MozeDeskTarget.parse(args['target'])!.identity);
        return true;
      case 'choose':
      case 'refresh':
        return {
          'name': 'Fixture',
          'binding': 'grant',
          'limited': false,
          'files': [
            {'id': 'entry', 'path': 'demo.dart', 'state': 'modified'}
          ]
        };
      case 'preview':
        return {
          'id': 'entry',
          'path': 'demo.dart',
          'review': 'receipt',
          'before': 'let x = 1;',
          'after': content
        };
      case 'revert':
        content = 'let x = 1;';
        return true;
      case 'save':
        content = args['edited'] as String;
        return true;
      default:
        return true;
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Native mock;
  setUp(() {
    mock = _Native();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_front, mock.onFront);
    messenger.setMockMethodCallHandler(_desk, mock.onDesk);
    addTearDown(() {
      messenger.setMockMethodCallHandler(_front, null);
      messenger.setMockMethodCallHandler(_desk, null);
    });
  });

  test(
      'B6 typed route with no owner ambiguity, no credential persistence or silent fallback',
      () {
    final local = _chat('first');
    expect(local.identity, 'chat||bot||first|');
    expect(MozeDeskTarget.parse(local.toMap())!.identity, local.identity);
    expect(MozeDeskTarget.parse({...local.toMap(), 'other': 'abc'}), isNull);
    expect(MozeDeskTarget.parse({...local.toMap(), 'threadId': '../foreign'}),
        isNull);
    expect(MozeDeskTarget.parse({...local.toMap(), 'groupId': 'g'}), isNull);
    expect(
        MozeDeskTarget.local(
            botId: 'bot', groupId: null, threadId: null, threads: _rows),
        isNull);
    final terminal =
        MozeDeskTarget.terminal(deviceId: 'phone', sessionId: 'term-one');
    expect(MozeDeskTarget.parse(terminal.toMap()), isNull);
    final scoped = MozeDeskTarget.parse(terminal.toMap(lease: _grant))!;
    expect(scoped.identity, isNot(contains(_grant)));
    expect(scoped.sessionId, 'term-one');
  });

  test(
      'B6 delegated session read rechecks pairing and grant; no command or stale result',
      () async {
    final target = MozeDeskTarget.parse(
        MozeDeskTarget.terminal(deviceId: 'phone', sessionId: 'term-one')
            .toMap(lease: _grant))!;
    Future<List<({String role, String text})>> read() =>
        MozeDeskRead.snapshot(target, alive: () => true, onExpiry: (_) {});
    final first = await read();
    expect(first.single.text, 'bounded output');
    expect(mock.relayCalls.single, {
      'id': 'phone',
      'kind': 'terminal.read',
      'grantId': _grant,
      'body': {'sessionId': 'term-one'}
    });
    mock.visits = 0;
    mock.revoked = true;
    await expectLater(read(), throwsFormatException);
    mock.revoked = false;
    mock.badReply = true;
    await expectLater(read(), throwsFormatException);
    expect(mock.relayCalls.every((m) => m['kind'] == 'terminal.read'), isTrue);
    final state = _lease();
    expect(MozeDeskRead.validGrant(state, 'phone', 'chat', grantId: _ticket),
        isFalse);
    expect(MozeDeskRead.validGrant(state, 'other', 'chat'), isFalse);
    expect(
        MozeDeskRead.validGrant(
            {...state, 'expiresAt': 1}, 'phone', 'terminal'),
        isFalse);
    expect(
        MozeDeskRead.validGrant({
          ...state,
          'scopes': ['chat']
        }, 'phone', 'terminal'),
        isFalse);
  });

  test(
      'B9 bounded diff retains line numbers, adjacent changes, newline and large rewrites',
      () {
    final lines =
        mozeReviewDiff('one\ntwo\nthree\nfour', 'one\n替换\nthree\nnew\nfour');
    expect(lines.map((e) => e.mark).join(), ' -+ + ');
    expect(lines[2], (oldLine: null, newLine: 2, mark: '+', text: '替换'));
    expect(mozeReviewDiff('a', 'a\n').last.mark, '+');
    expect(mozeReviewDiff('', ''), isEmpty);
    final huge = mozeReviewDiff(
        List.filled(8000, 'a').join('\n'), List.filled(8000, 'b').join('\n'));
    expect(huge.length, 16000);
    expect(huge.first.mark, '-');
    expect(huge.last.mark, '+');
  });

  Future<void> setupWindow(WidgetTester tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1120, 730);
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      tester.view.resetDevicePixelRatio();
      tester.view.resetPhysicalSize();
    });
  }

  Widget deck(String id,
      {double scale = 1,
      ValueChanged<MozeDeskTarget?>? onSelect,
      VoidCallback? newChat,
      Widget? child}) {
    return MaterialApp(
        builder: (context, body) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
                textScaler: TextScaler.linear(scale), disableAnimations: true),
            child: body!),
        home: Scaffold(
            body: MozeDesktopDeck(
          active: _chat(id),
          threads: _rows,
          ready: true,
          onSelect: onSelect ?? (_) {},
          onNewChat: newChat ?? () {},
          child: child ?? Text('Main editor $id'),
        )));
  }

  testWidgets('B8 two conversation panes, compact switch, 200% text and close',
      (tester) async {
    await setupWindow(tester);
    await tester.pumpWidget(deck('first'));
    await tester.pumpAndSettle();
    await tester.pumpWidget(deck('second'));
    await tester.pumpAndSettle();
    expect(find.text('Design notes'), findsOneWidget);
    expect(find.text('Review'), findsOneWidget);
    await tester.tap(find.byTooltip('Compare side by side'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Design notes').last);
    await tester.pumpAndSettle();
    expect(find.text('Main editor second'), findsOneWidget);
    expect(find.text('Body for first'), findsOneWidget);
    tester.view.physicalSize = const Size(420, 580);
    await tester.pumpWidget(deck('second', scale: 2));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Switch pane'), findsOneWidget);
    await tester.tap(find.byTooltip('Switch pane'));
    await tester.pumpAndSettle();
    expect(find.text('Main editor second'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets(
      'B9 bound folder preview, explicit save and release, no path injection',
      (tester) async {
    await setupWindow(tester);
    await tester.pumpWidget(deck('first'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Compare side by side'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Compare local folder…'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Choose folder…'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('demo.dart'));
    await tester.pumpAndSettle();
    expect(find.text('let x = 1;'), findsOneWidget);
    expect(find.text('let x = 2;'), findsOneWidget);
    await tester.tap(find.byTooltip('Edit this file'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'let x = 3;');
    await tester.tap(find.byTooltip('Review and save'));
    await tester.pumpAndSettle();
    expect(mock.content, 'let x = 3;');
    expect(mock.desktopCalls.where((e) => e['action'] == 'save').single, {
      'action': 'save',
      'id': 'entry',
      'binding': 'grant',
      'review': 'receipt',
      'edited': 'let x = 3;'
    });
    await tester.tap(find.byTooltip('Revert to the bound version'));
    await tester.pumpAndSettle();
    expect(mock.content, 'let x = 1;');
    await tester.tap(find.byTooltip('Close comparison'));
    await tester.pumpAndSettle();
    expect(
        mock.desktopCalls
            .where((e) => e['action'] == 'release')
            .single['binding'],
        'grant');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'B10 status reflects local tasks; exact tray callback; no bogus timer after dispose',
      (tester) async {
    await setupWindow(tester);
    var opened = 0;
    await tester.pumpWidget(deck('first', newChat: () => opened++));
    await tester.pumpAndSettle();
    final status = mock.desktopCalls.firstWhere((e) => e['action'] == 'status');
    expect(status['state'], 'localOnline');
    expect(status['running'], 1);
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        _desk.name,
        const StandardMethodCodec()
            .encodeMethodCall(const MethodCall('newChat')),
        (_) {});
    await tester.pump();
    expect(opened, 1);
    await tester.pumpWidget(const SizedBox());
    final count = mock.desktopCalls.length;
    await tester.pump(const Duration(seconds: 20));
    expect(mock.desktopCalls.length, count);
  });

  testWidgets(
      'B6 draft handshake blocks composing and failed saves; detach removes the old editor',
      (tester) async {
    await setupWindow(tester);
    final editor = GlobalKey();
    await tester.pumpWidget(deck('first',
        child: KeyedSubtree(
            key: editor,
            child: const FlutterChatPage(
                embedded: true, botId: 'bot', threadId: 'first'))));
    await tester.pumpAndSettle();
    final field = find.byType(TextField).first;
    await tester.enterText(field, 'draft');
    await tester.pump();
    Future<bool> flush() => mozeFlushDesktopEditor(editor.currentContext,
        threadId: 'first', botId: 'bot', groupId: '');
    expect(await flush(), isTrue);
    expect(mock.drafts['first'], 'draft');
    final input = tester.widget<TextField>(field).controller!;
    input.value = const TextEditingValue(
        text: 'pin',
        selection: TextSelection.collapsed(offset: 3),
        composing: TextRange(start: 0, end: 3));
    await tester.pump();
    expect(await flush(), isFalse);
    mock.failedSave = true;
    await tester.enterText(field, '拼');
    await tester.pump();
    expect(await flush(), isFalse);
    mock.failedSave = false;
    await tester.enterText(field, '拼音');
    await tester.pump();
    await tester.tap(find.byTooltip('Open in its own window'));
    await tester.pumpAndSettle();
    expect(mock.drafts['first'], '拼音');
    expect(mock.registry, [_chat('first').identity]);
    expect(find.byType(FlutterChatPage), findsNothing);
    expect(find.text('Show detached window'), findsOneWidget);
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        _desk.name,
        const StandardMethodCodec().encodeMethodCall(
            MethodCall('windowClosed', _chat('first').identity)),
        (_) {});
    await tester.pumpAndSettle();
    expect(find.byType(FlutterChatPage), findsOneWidget);
    expect(
        tester.widget<TextField>(find.byType(TextField).first).controller!.text,
        '拼音');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });
}
