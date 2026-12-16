// Production Mac sidebar, chat pane, keyboard and scoped delivery queue. Only
// the native channels are replaced. Tests never read the user's local records.
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/core/moze_bridge.dart';
import 'package:openmausbot_flutter/devices_add_page.dart';
import 'package:openmausbot_flutter/widgets/phone_collaboration.dart';
import 'package:openmausbot_flutter/main.dart' show HomeShell;
import 'package:openmausbot_flutter/widgets/moze_theme.dart';
import 'package:openmausbot_flutter/widgets/paired_phone_workspace.dart';
import 'package:openmausbot_flutter/workspace_scope.dart';

const _brand = 'pilot-1';
const _second = 'pilot-2';
const _bot = 'writer';
late String _grant;
const _newGrant = 'abdea33a-6cd0-47dc-bd43-24da279f1373';
const _shot = ValueKey('inline-capture');
const _events = MethodChannel('com.openmausbot.android/frontend/chat-events');
const _desk = MethodChannel('app.moze.macos/productivity');
const _local = {'mode': 'local', 'id': null};
const _first = 'Notes';
const _secondTitle = 'Report';
const _phone = 'PKC110';
const _reply = 'Start with a 10-minute walk to the station.';
const _question = 'How do I reach the lake?';
const _fragment = 'It starts here.';
const _screenshot =
    'iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAYAAABytg0kAAAAFUlEQVR4nGP8z8Dwn4GBgYEJRIAwAB8XAgICR7MUAAAAAElFTkSuQmCC';
const _draft = '说明明天的出发时间。';
const _desktopSize = Size(1150, 822);
const _conversation = 'review';
const _otherThread = 'later';
const _row = ('inline-phone', _brand, 'thread', _conversation);
const _reader = ('inline-phone', _brand, 'bot', _bot);
const _unread = ('inline-unread', 'thread', _conversation);

Finder _key<T>(T key) => find.byKey(ValueKey(key));
Finder get _editor => find.descendant(
    of: _key('inline-phone-chat'), matching: find.byType(TextField));

class _Native {
  _Native(this.t);
  final WidgetTester t;
  final controller = MozeInlinePhoneController();
  final requests = <Map>[];
  final native = <String>[];
  final _tickets = <String, Map>{};
  final _outbox = <String, Map<String, Object?>>{};
  final drafts = <String, String>{};
  final messages = <Map<String, Object?>>[
    {'role': 'user', 'id': 'm1', 'text': _question},
    {'role': 'assistant', 'id': 'm2', 'text': _reply}
  ];
  final attachments = <String>[];
  Map<String, Object?>? clipboard;
  final anchor = <String, String>{};
  String grant = _grant;
  bool paired = true, enabled = true, tls = true, connected = true;
  bool delegated = true, expired = false, hasBot = true;
  bool unread = true, bogusIndex = false, hasThread = true;
  bool busy = false, heldUnread = false, denyAnchor = false;
  int updatedAt = 44;
  bool duplicatePeer = false, revokedDuringRead = false;
  bool secondPhone = true;
  bool failStorage = false, rejectDraft = false;
  bool timeoutSendOnce = false, refuseSend = false;
  bool unconfirmed = false;
  String? preference = _brand;
  final grants = <String>['chat'];
  Completer<void>? pendingRead;
  Completer<void>? pendingSnapshot;
  Completer<void>? pendingSend;
  String? _queuedThread;
  int _rev = 0;
  int ttl = 300000;
  int _sn = 0;
  int opens = 0;
  bool pendingPair = false;
  bool issuing = false;
  bool pairing = false;
  bool published = false;
  bool grantPanel = false;
  bool signedPhone = false;
  bool echoSent = false;
  static const _computer = <String, Object?>{
    'id': 'desktop-001',
    'deviceId': _brand,
    'label': 'Studio',
    'pairedAt': 41,
  };
  int get sent => calls('chat.send').length;
  Iterable<Map> calls(String kind) => requests.where((r) => r['kind'] == kind);
  String _id(int n) =>
      'a66b498f-8204-40fb-85c9-${n.toString().padLeft(12, '0')}';
  Map<String, Object?> _state(String id) => {
        'v': 1,
        'deviceId': id,
        'connected': connected,
        if (delegated) ...{
          'grantId': grant,
          'delegated': true,
          'scopes': grants,
          'expiresAt':
              DateTime.now().millisecondsSinceEpoch + (expired ? -1 : 1200000),
        },
      };
  Map<String, Object?> _snapshot(String id) => {
        'v': 1,
        'snapshotId': _id(++_sn),
        'remainingMs': ttl,
        'deviceId': bogusIndex ? _second : id,
        'rows': [
          if (hasBot)
            {
              'kind': 'bot',
              'title': 'Travel assistant',
              'id': _bot,
              'botId': _bot,
              'unread': false,
              'busy': false
            },
          {
            'kind': 'bot',
            'title': 'New assistant',
            'id': 'empty',
            'botId': 'empty',
            'unread': false,
            'busy': false
          },
          if (hasThread)
            {
              'kind': 'thread',
              'title': _first,
              'id': _conversation,
              'botId': _bot,
              'unread': unread,
              'busy': busy,
              'updatedAt': updatedAt
            },
          {
            'kind': 'thread',
            'title': _secondTitle,
            'id': _otherThread,
            'botId': _bot,
            'unread': false,
            'busy': false,
            'updatedAt': 22
          },
        ],
      };

  Future<Object?> _invoke(MethodCall call) async {
    native.add(call.method);
    final args = call.arguments is Map ? call.arguments as Map : const {};
    switch (call.method) {
      case 'getPhoneCollaboration':
        return {
          'manualPaused': false,
          'enabled': signedPhone,
          'paused': false,
          'running': signedPhone,
          'online': signedPhone,
          'peerId': 'desktop-001',
          'expiresAt':
              signedPhone ? DateTime.now().millisecondsSinceEpoch + 3600000 : 0,
          'scopes': signedPhone ? grants : <String>[]
        };
      case 'getPairingOffers':
        return {
          'offers': <Object?>[
            if (issuing)
              {'id': 'offer', 'code': '012345', 'pairingRef': 'sample-ref'}
          ]
        };
      case 'createPairingOffer':
        issuing = true;
        return {
          'id': 'offer',
          'code': '012345',
          'pairingRef': 'sample-ref',
          'expiresAt': DateTime.now().millisecondsSinceEpoch + 120000
        };
      case 'getPrimaryCore':
        return preference == null
            ? null
            : {'version': 1, 'mode': 'phoneFirst', 'peerId': preference};
      case 'getActiveWorkspace':
        return _local;
      case 'pastePhoneRelayClipboard':
        return clipboard;
      case 'getComputerConnections':
        return [];
      case 'getLaunchTarget':
        return {'surface': null, 'page': null, 'newBot': false};
      case 'getHomeSnapshot':
        return {
          'activeWorkspace': _local,
          'running': true,
          'bots': [
            {'id': _bot, 'name': 'Mac assistant', 'threadId': _conversation}
          ],
          'threads': [
            {
              'threadId': _conversation,
              'botId': _bot,
              'title': 'Local copy',
              'updatedAt': 0,
              'busy': false,
              'unread': false
            }
          ]
        };
      case 'getPhoneAccessState':
        return {
          'enabled': enabled,
          'tls': tls,
          'supported': true,
          'ready': true,
          'devicesUnreadable': false,
          if (pairing)
            'pairingProgress': {
              'openRef': issuing ? 'sample-ref' : null,
              'receipt': published
                  ? {
                      'ref': 'sample-ref',
                      'id': _brand,
                      'confirmed': !pendingPair
                    }
                  : null
            },
          'pairedPhones': [
            if (paired)
              {
                'id': _brand,
                'name': _phone,
                'connected': connected,
                'pending': pendingPair,
                'modelName': _phone,
                'lastSeenAt': 1780000000000
              },
            if (duplicatePeer)
              {'id': _brand, 'name': 'Duplicate', 'connected': true},
            if (!pairing && secondPhone)
              {'id': _second, 'name': 'Second phone', 'connected': true},
          ]
        };
      case 'getPhoneRelayState':
        return _state(args['id'] as String);
      case 'getPairedPhoneSnapshot':
        final result = _snapshot(args['id'] as String);
        final pending = pendingSnapshot;
        if (pending != null) {
          pendingSnapshot = null;
          await pending.future;
        }
        return result;
      case 'readRelayOutbox':
        if (failStorage) throw PlatformException(code: 'unavailable');
        final scope = args['scope'] as Map;
        return _outbox[scope.toString()] ??
            {'storageId': 'a' * 64, 'value': null, 'rev': ''};
      case 'writeRelayOutbox':
        final scope = args['scope'] as Map;
        final key = scope.toString();
        final old = _outbox[key];
        if (failStorage || (old?['rev'] ?? '') != args['expected']) {
          throw PlatformException(code: 'stale');
        }
        final rev = args['value'] == null
            ? ''
            : (++_rev).toRadixString(16).padLeft(64, '0');
        _outbox[key] = {
          'storageId': 'a' * 64,
          'value': args['value'],
          'rev': rev
        };
        return rev;
      case 'requestPhoneRelay':
        requests.add(args);
        final ticket = _id(requests.length);
        _tickets[ticket] = args;
        return {'v': 1, 'id': ticket};
      case 'readPhoneRelay':
        final entry = _tickets[args['requestId']]!;
        final body = entry['body'] as Map;
        final thread = body['threadId'] as String? ?? '';
        final result = <String, Object?>{};
        var status = 'ok';
        switch (entry['kind']) {
          case 'chat.read':
            result.addAll({
              'title': thread == _conversation ? _first : _secondTitle,
              'draft': drafts[thread] ?? '',
              'anchor': anchor[thread],
              'attachmentNames': attachments.toList(),
              'messages': thread == _conversation
                  ? messages.toList()
                  : [
                      {'id': 'other', 'role': 'assistant', 'text': _fragment}
                    ],
            });
            if (pendingRead != null && thread == _conversation) {
              final pending = pendingRead!;
              pendingRead = null;
              await pending.future;
            }
            if (revokedDuringRead) delegated = false;
          case 'chat.anchor':
            if (denyAnchor) {
              status = 'denied';
              break;
            }
            // Mirror Android: a streaming reply can be bookmarked, but only
            // a settled latest assistant message can consume a normal badge.
            anchor[thread] = body['messageId'] as String;
            if (thread == _conversation &&
                !busy &&
                !heldUnread &&
                updatedAt > 0 &&
                messages.last['role'] == 'assistant' &&
                body['messageId'] == messages.last['id']) {
              unread = false;
            }
            result['saved'] = true;
          case 'chat.draft':
            if (rejectDraft ||
                body['expectedDraft'] != (drafts[thread] ?? '')) {
              status = 'denied';
            } else {
              drafts[thread] = body['text'] as String;
              result['saved'] = true;
            }
          case 'chat.send':
            if (pendingSend != null) {
              final pending = pendingSend!;
              pendingSend = null;
              await pending.future;
            }
            if (timeoutSendOnce) {
              timeoutSendOnce = false;
              connected = false;
              _queuedThread = thread;
              throw PlatformException(code: 'offline');
            }
            if (refuseSend) {
              status = 'denied';
            } else {
              result['accepted'] = true;
              if (echoSent) {
                messages
                    .add({'role': 'user', 'id': 'm3', 'text': body['text']});
                messages.add({
                  'role': 'assistant',
                  'id': 'm4',
                  'text': 'The first bus leaves at 09:10.'
                });
              }
              _queuedThread = null;
            }
          case 'file.list':
            result['items'] = [
              {
                'id': 'file-1',
                'name': 'Guide.md',
                'size': 123,
                'directory': false
              }
            ];
          case 'task.list':
            result['items'] = [
              {'id': 'task1', 'title': 'Check document', 'state': 'running'}
            ];
          case 'terminal.read':
            result['sessions'] = [
              {'id': 'pty', 'label': 'Phone terminal'}
            ];
            if (body['sessionId'] != null) result['text'] = 'Example output';
          case 'terminal.input':
            result['accepted'] = true;
          case 'clipboard.read':
            result['text'] = 'Shared test value';
          case 'chat.file':
            result['accepted'] = true;
          case 'photo.recent':
            result['items'] = [];
          default:
            throw StateError('Unexpected test operation');
        }
        if (unconfirmed) status = 'pending';
        return {'v': 1, 'status': status, 'body': result};
      default:
        return null;
    }
  }

  Future<void> show({
    bool home = false,
    bool detached = false,
    String? panel,
    String? selected = _brand,
    double scale = 1,
    Size size = _desktopSize,
    bool dark = false,
    String? windowGrant,
  }) async {
    debugDefaultTargetPlatformOverride =
        grantPanel ? TargetPlatform.android : TargetPlatform.macOS;
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(mozeFrontendChannel, _invoke);
    messenger.setMockMethodCallHandler(_desk, (call) async => null);
    messenger.setMockMethodCallHandler(_events, (call) async => null);
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      messenger.setMockMethodCallHandler(mozeFrontendChannel, null);
      messenger.setMockMethodCallHandler(_desk, null);
      messenger.setMockMethodCallHandler(_events, null);
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
      MozeSnapshotCache.shared.clearAll();
    });
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    if (Platform.environment['MOZE_MAC_INLINE_CAPTURE'] != null &&
        (home || detached || pairing || grantPanel)) {
      await t.runAsync(() async {
        await (FontLoader('MaterialIcons')
              ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf')))
            .load();
        for (final family in ['GoogleSans', 'NotoSansSC']) {
          await (FontLoader(family)
                ..addFont(rootBundle.load('assets/fonts/$family-Variable.ttf')))
              .load();
        }
      });
    }
    final Widget child;
    if (pairing) {
      child = DeviceAddPage(onPhoneRegistryChanged: () async {});
    } else if (grantPanel) {
      child = const Scaffold(
          body: SafeArea(
              child: SingleChildScrollView(
                  padding: EdgeInsets.all(16),
                  child: PhoneCollaborationPanel(
                      computer: _computer, canStart: true))));
    } else if (panel != null) {
      child = PairedPhoneWorkspace(
          initialDeviceId: _brand,
          initialAction: panel,
          onManageDevices: () {});
    } else if (home) {
      child = HomeShell(
          onThemeChanged: (_) {},
          appearanceMode: dark ? 'dark' : 'light',
          language: 'en',
          onLanguageChanged: (_) {});
    } else if (detached) {
      child = Scaffold(
          body: MozeInlinePhoneWindow(
              deviceId: _brand,
              botId: _bot,
              threadId: _conversation,
              grantId: windowGrant ?? _grant));
    } else {
      child = Scaffold(
          body: Row(children: [
        SizedBox(
            width: 245,
            child: SingleChildScrollView(
                child: MozeInlinePhoneSidebar(
                    controller: controller,
                    onOpen: () => opens++,
                    onManage: () {}))),
        Expanded(
            child: MozeInlinePhonePane(
                controller: controller,
                fallback: const Text('Local workspace'))),
      ]));
      controller.selectDevice(selected);
    }
    await t.pumpWidget(RepaintBoundary(
        key: _shot,
        child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: buildMozeTheme(dark ? Brightness.dark : Brightness.light,
                amoled: false,
                platform:
                    grantPanel ? TargetPlatform.android : TargetPlatform.macOS),
            builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(scale)),
                child: child!),
            home: child)));
    await advance();
    await t.pump(const Duration(milliseconds: 260));
    await advance();
  }

  Future<void> advance([int n = 4]) async {
    for (var i = 0; i < n; i++) {
      await t.pump(const Duration(milliseconds: 16));
    }
  }

  Future<void> tap(Finder finder) async {
    await t.ensureVisible(finder);
    await t.pump();
    await t.tap(finder);
    await advance();
  }

  Future<void> open([(String, String, String, String) key = _row]) =>
      tap(_key(key));

  Future<void> reload() => tap(_key('inline-reload'));
  Future<void> tool(String label) async {
    await tap(find.byTooltip('Attachments and options'));
    await t.pumpAndSettle();
    await t.tap(find.text(label));
    await t.pumpAndSettle();
  }

  Future<void> send() async {
    await t.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await advance();
  }

  Future<void> paste() async {
    await t.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyV);
    await t.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await advance();
  }

  Future<void> text(String value) async {
    await t.enterText(_editor, value);
    await t.pump();
  }

  TextEditingController get input => t.widget<TextField>(_editor).controller!;
  Future<void> snap(String name) async {
    final dir = Platform.environment['MOZE_MAC_INLINE_CAPTURE'];
    if (dir == null) return;
    await advance();
    final layer = t.renderObject<RenderRepaintBoundary>(find.byKey(_shot));
    await t.runAsync(() async {
      final image = await layer.toImage(pixelRatio: 1.5);
      try {
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        await File('$dir/${grantPanel ? 'android' : 'mac'}-inline-$name.png')
            .writeAsBytes(bytes!.buffer.asUint8List());
      } finally {
        image.dispose();
      }
    });
  }

  Future<void> finish() async {
    await t.pumpWidget(const SizedBox.shrink());
    controller.dispose();
    await t.pump();
    expect(native, isNot(contains('setActiveWorkspace')));
    expect(native, isNot(contains('sendChatMessage')));
    expect(native, isNot(contains('setPrimaryCore')));
    expect(t.takeException(), isNull);
  }
}

void main() {
  int nonce = 0;
  setUp(() {
    _grant = '7315336c-daef-4284-89ef-${(++nonce).toString().padLeft(12, '0')}';
  });

  testWidgets(
      'HomeShell restores explicit phone in real sidebar + main chat; resize retains editor',
      (t) async {
    final h = _Native(t);
    h.drafts[_conversation] = _draft;
    h.attachments.add('Lake trip.pdf');
    await h.show(home: true);
    expect(_key(_row), findsOneWidget);
    expect(h.requests, isEmpty);
    await h.snap('granted');
    await h.open();
    expect(_key('inline-phone-chat'), findsOneWidget);
    expect(find.text(_reply), findsOneWidget);
    expect(find.textContaining('Lake trip.pdf'), findsOneWidget);
    expect(h.input.text, isEmpty);
    await t.pump(const Duration(milliseconds: 420));
    await h.snap('handoff');
    await h.tap(_key('inline-resume'));
    expect(h.input.text, _draft);
    final input = h.input;
    for (final size in [
      const Size(690, 450),
      const Size(510, 380),
      _desktopSize
    ]) {
      t.view.physicalSize = size;
      await h.advance();
      await t.pump(const Duration(milliseconds: 300));
      if (size.width == 510) await h.snap('narrow');
      expect(h.input, same(input));
      expect(h.input.text, _draft);
      expect(t.takeException(), isNull);
    }
    await h.snap('resumed');
    expect(h.calls('chat.read').first['grantId'], _grant);
    await h.tap(_key('inline-close'));
    expect(_key('inline-phone-chat'), findsNothing);
    await h.finish();
  });

  testWidgets('Phone-first with no selection never chooses first paired phone',
      (t) async {
    final h = _Native(t)..preference = null;
    await h.show(home: true);
    expect(_key(_row), findsNothing);
    expect(h.native, isNot(contains('getPairedPhoneSnapshot')));
    expect(h.requests, isEmpty);
    await h.finish();
  });

  testWidgets('HomeShell mounts the only paired phone without a preference',
      (t) async {
    final h = _Native(t)
      ..preference = null
      ..secondPhone = false;
    await h.show(home: true);
    expect(_key(_row), findsOneWidget);
    expect(h.native, contains('getPairedPhoneSnapshot'));
    await h.finish();
  });

  testWidgets(
      'Assistant opens latest thread; exact latest receipt refreshes badge; orphan remains inaccessible',
      (t) async {
    final h = _Native(t);
    await h.show();
    expect(_key(_unread), findsOneWidget);
    await h.open(_reader);
    expect(h.opens, 1);
    expect(h.controller.selectedThread?.id, _conversation);
    expect(h.controller.visibleMessages().last['text'], _reply);
    await t.pump(const Duration(milliseconds: 600));
    await h.advance();
    expect(h.anchor[_conversation], 'm2');
    expect(_key(_unread), findsNothing);
    expect(h.requests.every((r) => r['grantId'] == _grant && r['id'] == _brand),
        isTrue);
    await h.open(('inline-phone', _brand, 'bot', 'empty'));
    expect(h.controller.selectedThread, isNull);
    expect(h.controller.visibleMessages(), isEmpty);
    expect(find.textContaining('Start one on the phone'), findsOneWidget);
    h.hasBot = false;
    await h.controller.refresh();
    await h.advance();
    expect(_key(_row), findsNothing);
    await h.finish();
  });

  testWidgets('Retry restores the previous phone prompt into the composer',
      (t) async {
    final h = _Native(t);
    await h.show();
    await h.open();
    await h.advance();
    expect(find.text('Retry'), findsOneWidget);
    await h.tap(find.text('Retry'));
    expect(h.input.text, _question);
    await h.finish();
  });

  testWidgets('Phone chat header switches between the assistant conversations',
      (t) async {
    final h = _Native(t);
    await h.show();
    await h.open();
    await h.advance();
    await t.tap(find.byKey(const ValueKey('inline-conversations')));
    await t.pumpAndSettle();
    await t.tap(find.widgetWithText(PopupMenuItem<String>, _secondTitle));
    await t.pumpAndSettle();
    expect(h.controller.selectedThread?.id, _otherThread);
    await h.finish();
  });

  testWidgets('Cmd+V pastes a clipboard screenshot into attachment review',
      (t) async {
    final h = _Native(t);
    h.clipboard = {
      'name': 'Screenshot 2026-12-14 at 22.30.15.png',
      'data': _screenshot,
    };
    await h.show();
    await h.open();
    await h.advance();
    await h.text('Look at this');
    await h.paste();
    await t.pumpAndSettle();
    expect(find.text('Screenshot 2026-12-14 at 22.30.15.png · 78 B'),
        findsOneWidget);
    expect(find.byType(Image), findsOneWidget);
    await h.tap(find.text('Send'));
    await t.pumpAndSettle();
    await h.advance();
    final request = h.calls('chat.file').single;
    expect(request['kind'], 'chat.file');
    final body = request['body'] as Map;
    expect(body['name'], 'Screenshot 2026-12-14 at 22.30.15.png');
    expect(body['data'], _screenshot);
    expect(body['text'], 'Look at this');
    expect(h.input.text, isEmpty);
    await h.finish();
  });

  testWidgets('Cmd+V still pastes plain text when the clipboard has no file',
      (t) async {
    final h = _Native(t);
    await h.show();
    await h.open();
    await h.advance();
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.getData') return {'text': '示例\n附件'};
      if (call.method == 'Clipboard.hasStrings') return {'value': true};
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await h.text('a old b');
    h.input.selection = const TextSelection(baseOffset: 2, extentOffset: 5);
    await t.pump();
    await h.paste();
    await t.pumpAndSettle();
    expect(h.input.text, 'a 示例\n附件 b');
    expect(h.requests.where((r) => r['kind'] == 'chat.send'), isEmpty);
    await h.finish();
  });

  testWidgets(
      'IME preedit protected; autosave CAS and single send keep the next draft',
      (t) async {
    final h = _Native(t);
    await h.show();
    await h.open();
    await h.text('nihao');
    t.testTextInput.updateEditingValue(const TextEditingValue(
        text: 'nihao',
        selection: TextSelection.collapsed(offset: 5),
        composing: TextRange(start: 0, end: 5)));
    await t.pump(const Duration(milliseconds: 1000));
    await h.send();
    expect(h.sent, 0);
    expect(h.calls('chat.draft'), isEmpty);
    expect(await h.controller.flushEdits(), false);
    t.testTextInput.updateEditingValue(const TextEditingValue(
        text: '你好', selection: TextSelection.collapsed(offset: 2)));
    await t.pump();
    await t.pump(const Duration(milliseconds: 900));
    await h.advance();
    expect(h.drafts[_conversation], '你好');
    final wait = Completer<void>();
    h.pendingSend = wait;
    await h.send();
    await h.send();
    expect(h.sent, 1);
    final body = h.calls('chat.send').single['body'] as Map;
    expect(body['clientId'], matches(RegExp(r'^moze_[0-9a-f]{64}$')));
    expect(body['text'], '你好');
    expect(body['threadId'], _conversation);
    await h.text('Another question');
    wait.complete();
    await h.advance();
    expect(h.sent, 1);
    expect(h.input.text, 'Another question');
    expect(await h.controller.flushEdits(), true);
    expect(h.drafts[_conversation], 'Another question');
    await h.finish();
  });

  testWidgets('Storage denial and malformed remote basenames fail closed',
      (t) async {
    final h = _Native(t)..failStorage = true;
    await h.show();
    await h.open();
    expect(find.textContaining('secure outbox'), findsOneWidget);
    await h.text('Do not send yet');
    await h.send();
    expect(h.sent, 0);
    expect(h.input.text, 'Do not send yet');
    h.failStorage = false;
    await h.reload();
    await h.tap(_key('inline-close'));
    h.attachments.add('../private.txt');
    await h.open();
    expect(find.textContaining('private.txt'), findsNothing);
    expect(_editor, findsNothing);
    expect(h.controller.visibleMessages(), isEmpty);
    await h.finish();
  });

  testWidgets('Late relay and stale search rows never open a different target',
      (t) async {
    final h = _Native(t);
    await h.show();
    final delay = Completer<void>();
    h.pendingRead = delay;
    await h.open();
    await h.open(('inline-phone', _brand, 'thread', _otherThread));
    expect(find.text(_fragment), findsOneWidget);
    delay.complete();
    await h.advance();
    expect(find.text(_reply), findsNothing);
    expect(h.controller.visibleMessages().single['text'], _fragment);
    final result = {
      'deviceId': _brand,
      'grantId': _grant,
      'threadId': _conversation,
      'botId': _bot,
      'messageId': 'm2'
    };
    for (final key in ['deviceId', 'grantId', 'botId', 'threadId']) {
      expect(
          h.controller.openSearchResult({...result, key: 'untrusted'}), false);
    }
    expect(h.controller.selectedThread?.id, _otherThread);
    expect(h.controller.openSearchResult(result), true);
    await h.advance();
    expect(find.text(_reply), findsOneWidget);
    h.grant = _newGrant;
    await h.controller.refresh();
    await h.advance();
    expect(find.text(_reply), findsNothing);
    expect(h.controller.visibleMessages(), isEmpty);
    expect(h.controller.openSearchResult(result), false);
    await h.finish();
  });

  testWidgets(
      'Detached window: lease rotation hides conversation, draft, and denies old identity',
      (t) async {
    final h = _Native(t);
    await h.show(detached: true);
    expect(find.text(_reply), findsOneWidget);
    await h.text('Work in progress');
    final state =
        t.state<MozeInlinePhoneWindowState>(find.byType(MozeInlinePhoneWindow));
    expect(await state.flushEdits(), true);
    expect(h.drafts[_conversation], 'Work in progress');
    h.grant = _newGrant;
    await t.pump(const Duration(seconds: 4));
    await h.advance();
    expect(_editor, findsNothing);
    expect(find.textContaining('Work in progress'), findsNothing);
    expect(find.text(_reply), findsNothing);
    expect(h.requests.where((r) => r['grantId'] == _newGrant), isEmpty);
    await h.finish();
  });

  testWidgets(
      'Grant revoked between read and receipt erases content; unpair removes index',
      (t) async {
    final h = _Native(t)..revokedDuringRead = true;
    await h.show();
    await h.open();
    expect(find.text(_reply), findsNothing);
    expect(h.controller.grantId, isNull);
    expect(h.controller.visibleMessages(), isEmpty);
    h.delegated = true;
    h.revokedDuringRead = false;
    h.grant = _newGrant;
    await h.controller.refresh();
    await h.advance();
    await h.open();
    expect(find.text(_reply), findsOneWidget);
    h.paired = false;
    await h.controller.refresh();
    await h.advance();
    expect(find.textContaining('no longer paired'), findsOneWidget);
    expect(_key(_row), findsNothing);
    expect(_editor, findsNothing);
    await h.finish();
  });

  testWidgets(
      'One uncertain send retries only on the original phone with original ID',
      (t) async {
    final h = _Native(t)..timeoutSendOnce = true;
    await h.show();
    await h.open();
    await h.text('one copy');
    await h.send();
    expect(h.sent, 1);
    expect(h._queuedThread, _conversation);
    expect(h.controller.visibleMessages(), isEmpty);
    expect(find.text(_reply), findsNothing);
    h.connected = true;
    await h.controller.refresh();
    await h.advance();
    expect(h.sent, 2);
    expect(h.calls('chat.send').map((r) => r['body']['clientId']).toSet(),
        hasLength(1));
    expect(
        h
            .calls('chat.send')
            .every((r) => r['id'] == _brand && r['grantId'] == _grant),
        isTrue);
    expect(h._queuedThread, isNull);
    expect(h.input.text, isEmpty);
    await h.finish();
  });

  testWidgets(
      'Remote draft collision never replaces local composition or silently auto-retries',
      (t) async {
    final h = _Native(t);
    await h.show();
    await h.open();
    await h.text('pending');
    h.drafts[_conversation] = 'new phone idea';
    await t.pump(const Duration(milliseconds: 950));
    await h.advance();
    expect(h.calls('chat.draft'), hasLength(1));
    expect(h.input.text, 'pending');
    expect(find.textContaining('Delivery paused'), findsOneWidget);
    await t.pump(const Duration(seconds: 4));
    await h.advance();
    expect(h.calls('chat.draft'), hasLength(1));
    expect(h.input.text, 'pending');
    expect(h.drafts[_conversation], 'new phone idea');
    await h.send();
    expect(h.sent, 0);
    await h.finish();
  });

  testWidgets(
      'Profile generation, TLS and lease fences deny cross-workspace exposure',
      (t) async {
    final h = _Native(t)..tls = false;
    await h.show();
    expect(_key(_row), findsNothing);
    h.tls = true;
    h.grants.clear();
    await h.controller.refresh();
    expect(h.controller.grantId, isNull);
    h.grants.add('chat');
    h.bogusIndex = true;
    await h.controller.refresh();
    expect(h.controller.grantId, isNull);
    h.bogusIndex = false;
    h.expired = true;
    await h.controller.refresh();
    await h.advance();
    expect(find.text('Chat access expired'), findsOneWidget);
    h.expired = false;
    final wait = Completer<void>();
    h.pendingSnapshot = wait;
    final old = h.controller.refresh();
    await h.advance();
    final transition = WorkspaceScope.beginSwitch();
    WorkspaceScope.endSwitch(transition);
    wait.complete();
    await old;
    await h.advance();
    expect(h.controller.visibleMessages(), isEmpty);
    expect(_key(_row), findsNothing);
    expect(h.requests, isEmpty);
    await h.finish();
  });

  testWidgets(
      '200% typography in compact companion; only photos use one-shot approval',
      (t) async {
    final h = _Native(t);
    await h.show(
        detached: true, size: const Size(320, 380), scale: 2, dark: true);
    expect(find.text(_reply), findsOneWidget);
    await h.snap('detached-dark-320-200');
    await h.tool('Phone photos');
    expect(h.calls('photo.recent'), hasLength(1));
    expect(h.calls('photo.recent').single.containsKey('grantId'), false);
    expect(h.calls('chat.read').single['grantId'], _grant);
    await h.finish();
  });

  testWidgets(
      'Mac model uses a separate text buffer and never syncs its drafts to the phone',
      (t) async {
    final h = _Native(t);
    await h.show();
    await h.open();
    await h.text('Phone only');
    await h.tap(find.byTooltip('Use Mac model'));
    await t.pump(const Duration(milliseconds: 350));
    await h.tap(find.text('writer · Local copy'));
    await t.pump(const Duration(milliseconds: 350));
    expect(h.input.text, isEmpty);
    expect(find.text('Mac · writer · Local copy'), findsOneWidget);
    await h.text('Private Mac text');
    await t.pump(const Duration(milliseconds: 1200));
    expect(h.calls('chat.draft'), isEmpty);
    expect(await h.controller.flushEdits(), false);
    expect(h.drafts, isEmpty);
    await h.tap(find.byTooltip('Switch to phone model'));
    expect(h.input.text, 'Phone only');
    await t.pump(const Duration(milliseconds: 900));
    await h.advance();
    expect(h.drafts[_conversation], 'Phone only');
    await h.tap(find.byTooltip('Use Mac model'));
    await t.pump(const Duration(milliseconds: 350));
    await h.tap(find.text('writer · Local copy'));
    await t.pump(const Duration(milliseconds: 350));
    expect(h.input.text, 'Private Mac text');
    expect(h.requests.where((r) => r.toString().contains('Private Mac text')),
        isEmpty);
    await h.finish();
  });

  testWidgets(
      'Mac Pair panel requires exact receipt and a confirmed device before showing success',
      (t) async {
    final h = _Native(t)
      ..pairing = true
      ..paired = false;
    await h.show(size: const Size(1030, 1100));
    await h.tap(_key('create-pairing-offer'));
    await t.pump(const Duration(milliseconds: 350));
    expect(find.text('012345'), findsOneWidget);
    await h.snap('pair-offer');
    h.issuing = false;
    h.published = true;
    h.paired = true;
    h.pendingPair = true;
    await t.pump(const Duration(milliseconds: 1100));
    await h.advance();
    expect(find.text('Phone paired successfully'), findsNothing);
    h.pendingPair = false;
    await t.pump(const Duration(milliseconds: 1100));
    await h.advance();
    expect(find.text('Phone paired successfully'), findsOneWidget);
    expect(_key('paired-phone-$_brand'), findsOneWidget);
    await h.snap('pair-success');
    await h.finish();
  });

  testWidgets(
      'Android phone grant panel at 320 dp 200%: explicit permissions and current Mac',
      (t) async {
    final h = _Native(t)..grantPanel = true;
    await h.show(size: const Size(320, 800), scale: 2, dark: true);
    await h.tap(_key('grant-options'));
    await t.pump(const Duration(milliseconds: 360));
    expect(_key('grant-scope-chat'), findsOneWidget);
    await t.ensureVisible(_key('grant-scope-chat'));
    await h.advance();
    await h.snap('scopes-dark-320-200');
    expect(h.native, isNot(contains('setPhoneCollaboration')));
    await h.finish();
  });

  testWidgets(
      'Android granted state is visible and both pause and revoke remain available',
      (t) async {
    final h = _Native(t)
      ..grantPanel = true
      ..signedPhone = true;
    h.grants.addAll(['files', 'tasks', 'terminal']);
    await h.show(size: const Size(390, 696));
    expect(_key('grant-revoke'), findsOneWidget);
    expect(_key('grant-pause'), findsOneWidget);
    await h.snap('grant');
    await h.finish();
  });

  testWidgets(
      'Main shell: offline then reconnect, Cmd+Enter, live message and narrow phone rail',
      (t) async {
    final h = _Native(t)
      ..connected = false
      ..echoSent = true;
    await h.show(home: true, dark: true);
    expect(find.text('Phone offline'), findsOneWidget);
    expect(_key(_row), findsNothing);
    expect(h.requests, isEmpty);
    await h.snap('offline-dark');
    h.connected = true;
    await h.tap(_key('inline-phone-refresh'));
    await h.open();
    await h.text('When does the first bus leave?');
    await h.send();
    expect(h.sent, 1);
    await t.pump(const Duration(milliseconds: 400));
    await h.advance();
    expect(find.text('The first bus leaves at 09:10.'), findsOneWidget);
    await h.snap('sent-dark');
    t.view.physicalSize = const Size(510, 450);
    await t.pump();
    await t.pump(const Duration(milliseconds: 350));
    await h.advance();
    await h.tap(_key('desktop-phone-rail-501'));
    await t.pump(const Duration(milliseconds: 350));
    await h.snap('narrow-phone-rail');
    await h.open(('inline-phone', _brand, 'thread', _otherThread));
    await t.pump(const Duration(milliseconds: 380));
    await h.advance();
    expect(find.text(_fragment), findsOneWidget);
    expect(find.text(_reply), findsNothing);
    await h.finish();
  });

  testWidgets(
      'Actual context menu anchored to phone row retains identity across refresh',
      (t) async {
    final h = _Native(t);
    await h.show(home: true);
    final f = _key(_row);
    await t.ensureVisible(f);
    await t.pump();
    await t.tap(f, buttons: 2);
    await t.pump();
    await t.pump(const Duration(milliseconds: 580));
    await h.advance();
    expect(find.text('Copy title'), findsOneWidget);
    await h.snap('menu');
    await h.tap(find.text('Open conversation'));
    await t.pump(const Duration(milliseconds: 500));
    await h.advance();
    expect(find.text(_reply), findsOneWidget);
    await h.finish();
  });

  testWidgets(
      'Unconfirmed pair and stale foreground permission cannot read or restore content',
      (t) async {
    final h = _Native(t)..pendingPair = true;
    await h.show();
    expect(_key(_row), findsNothing);
    expect(h.requests, isEmpty);
    h.pendingPair = false;
    await h.controller.refresh();
    await h.advance();
    await h.open();
    expect(find.text(_reply), findsOneWidget);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    // Flutter disables scheduling while hidden. Explicitly sample what the
    // next actual frame could expose before letting a refresh complete.
    expect(h.controller.visibleMessages(), isEmpty);
    t.binding.scheduleForcedFrame();
    await h.advance();
    expect(h.controller.visibleMessages(), isEmpty);
    expect(find.text(_reply), findsNothing);
    h.delegated = false;
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await h.advance();
    expect(_key(_row), findsNothing);
    expect(find.text(_reply), findsNothing);
    expect(h.calls('chat.read'), hasLength(1));
    await h.finish();
  });

  testWidgets(
      'Scoped file list uses expected lease; rotated lease drops the previous projection',
      (t) async {
    final h = _Native(t);
    h.grants.add('files');
    await h.show(panel: 'files');
    await h.tap(_key('relay-browse'));
    expect(h.calls('file.list').single['grantId'], _grant);
    expect(find.text('Guide.md'), findsOneWidget);
    await t.pump(const Duration(seconds: 6));
    await h.advance();
    expect(find.text('Guide.md'), findsOneWidget);
    h.grant = _newGrant;
    await t.pump(const Duration(seconds: 6));
    await h.advance();
    expect(find.text('Guide.md'), findsNothing);
    expect(h.calls('file.list'), hasLength(1));
    await h.finish();
  });

  testWidgets(
      'Persistent task list is scoped; access is not silently reused after downgrade',
      (t) async {
    final h = _Native(t);
    h.grants.add('tasks');
    await h.show(panel: 'tasks');
    await h.tap(_key('relay-watch'));
    expect(h.calls('task.list').single['grantId'], _grant);
    expect(find.text('Check document'), findsOneWidget);
    h.grants.remove('tasks');
    await t.pump(const Duration(seconds: 4));
    await h.advance();
    expect(h.calls('task.list'), hasLength(1));
    expect(find.text('Check document'), findsNothing);
    await h.finish();
  });

  testWidgets(
      'Terminal mirroring uses grant only for read; PTY input is always manual',
      (t) async {
    final h = _Native(t);
    h.grants.add('terminal');
    await h.show(panel: 'terminal');
    await h.tap(_key('relay-sessions'));
    await h.tap(find.text('Phone terminal'));
    expect(h.calls('terminal.read'), hasLength(2));
    expect(
        h.calls('terminal.read').every((r) => r['grantId'] == _grant), isTrue);
    expect(find.text('Example output'), findsOneWidget);
    await t.enterText(_key('relay-editor'), 'sample');
    await t.pump();
    await h.tap(_key('relay-input'));
    expect(h.calls('terminal.input').single.containsKey('grantId'), false);
    await h.finish();
  });

  testWidgets(
      'Delegated chat read survives snapshot ID rotation and cannot inherit a new grant',
      (t) async {
    final h = _Native(t);
    await h.show(panel: 'chat');
    await h.tap(find.text(_first));
    await h.tap(_key('relay-read-chat'));
    expect(h.calls('chat.read').single['grantId'], _grant);
    expect(find.text(_reply), findsOneWidget);
    await t.pump(const Duration(seconds: 6));
    await h.advance();
    expect(find.text(_reply), findsOneWidget);
    h.delegated = false;
    await h.tap(_key('relay-read-chat'));
    expect(h.calls('chat.read'), hasLength(1));
    expect(find.text(_reply), findsNothing);
    await h.finish();
  });

  testWidgets(
      'A foreign or stale preview cannot change the active editor while typing',
      (t) async {
    final h = _Native(t);
    await h.show();
    await h.open();
    await h.text('Local pending');
    h.drafts[_conversation] = 'Other draft';
    await h.reload();
    expect(h.input.text, 'Local pending');
    await h.tap(_key('inline-resume'));
    expect(_key('inline-confirm-draft'), findsOneWidget);
    h.delegated = false;
    await h.controller.refresh();
    await h.advance();
    expect(_editor, findsNothing);
    expect(_key('inline-confirm-draft'), findsNothing);
    expect(find.textContaining('Other draft'), findsNothing);
    expect(h.calls('chat.draft'), isEmpty);
    await h.finish();
  });
  testWidgets(
      'No frame between hide and resume still reacquires the editor and its save hook',
      (t) async {
    final h = _Native(t);
    await h.show();
    await h.open();
    await h.text('Unsynced before hide');
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    expect(h.controller.visibleMessages(), isEmpty);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await h.controller.refresh();
    await h.advance();
    expect(h.input.text, 'Unsynced before hide');
    expect(await h.controller.flushEdits(), isTrue);
    expect(h.drafts[_conversation], 'Unsynced before hide');
    await h.finish();
  });

  testWidgets(
      'A1 same ID and text settle after a busy bookmark; only one final receipt',
      (t) async {
    final h = _Native(t)..busy = true;
    await h.show();
    await h.open();
    await t.pump(const Duration(milliseconds: 600));
    await h.advance();
    expect(h.calls('chat.anchor'), hasLength(1));
    expect(h.anchor[_conversation], 'm2');
    expect(_key(_unread), findsOneWidget);
    await h.reload();
    await t.pump(const Duration(milliseconds: 650));
    await h.advance();
    expect(h.calls('chat.anchor'), hasLength(1));
    h.busy = false;
    await h.controller.refresh();
    await h.advance();
    await h.reload();
    await t.pump(const Duration(milliseconds: 650));
    await h.advance();
    expect(h.calls('chat.anchor'), hasLength(2));
    expect(h.calls('chat.anchor').every((e) => e['body']['messageId'] == 'm2'),
        isTrue);
    expect(_key(_unread), findsNothing);
    expect(h.unread, isFalse);
    await h.finish();
  });

  testWidgets(
      'A1 manual unread wins after completion and snapshot churn cannot spam receipts',
      (t) async {
    final h = _Native(t)
      ..busy = true
      ..heldUnread = true;
    await h.show();
    await h.open();
    await t.pump(const Duration(milliseconds: 600));
    await h.advance();
    h.busy = false;
    h.updatedAt++;
    await h.controller.refresh();
    await h.advance();
    for (int i = 0; i < 5; i++) {
      await h.reload();
      await t.pump(const Duration(milliseconds: 680));
      await h.advance();
      await h.controller.refresh();
      await h.advance();
    }
    expect(h.calls('chat.anchor'), hasLength(2));
    expect(_key(_unread), findsOneWidget);
    await h.finish();
  });

  testWidgets(
      'A1 scrolling up before settlement never marks an off-screen latest reply',
      (t) async {
    final h = _Native(t)..busy = true;
    h.messages.insertAll(
        0,
        List.generate(
            24,
            (i) => {
                  'role': 'assistant',
                  'id': 'older$i',
                  'text': 'Earlier message $i'
                }));
    await h.show(size: const Size(900, 480));
    await h.open();
    await t.pump(const Duration(milliseconds: 600));
    await h.advance();
    expect(h.anchor[_conversation], 'm2');
    final scroll =
        t.widget<SingleChildScrollView>(_key('inline-transcript')).controller!;
    scroll.jumpTo(0);
    await h.advance();
    h.busy = false;
    h.updatedAt++;
    await h.controller.refresh();
    await h.advance();
    await h.reload();
    await t.pump(const Duration(milliseconds: 650));
    await h.advance();
    expect(h.unread, isTrue);
    expect(h.calls('chat.anchor').where((e) => e['body']['messageId'] == 'm2'),
        hasLength(1));
    expect(_key('inline-latest'), findsOneWidget);
    await h.tap(_key('inline-latest'));
    await t.pump(const Duration(milliseconds: 650));
    await h.advance();
    expect(h.unread, isFalse);
    expect(_key(_unread), findsNothing);
    await h.finish();
  });

  testWidgets(
      'A1 permanent refusal is not replayed by a new read or draft refresh',
      (t) async {
    final h = _Native(t)..denyAnchor = true;
    await h.show();
    await h.open();
    await t.pump(const Duration(milliseconds: 650));
    await h.advance();
    expect(h.calls('chat.anchor'), hasLength(1));
    for (int i = 0; i < 3; i++) {
      h.drafts[_conversation] = 'draft $i';
      await h.reload();
      await t.pump(const Duration(milliseconds: 650));
      await h.advance();
    }
    expect(h.calls('chat.anchor'), hasLength(1));
    expect(_key(_unread), findsOneWidget);
    await h.finish();
  });
}
