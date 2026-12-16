import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/core/moze_bridge.dart';
import 'package:openmausbot_flutter/widgets/moze_theme.dart';
import 'package:openmausbot_flutter/widgets/paired_phone_workspace.dart';

const _ticket = '00000000-0000-4000-8000-000000000001';
const _token = '00000000-0000-4000-8000-000000000002';
const _drop = MethodChannel('app.moze.macos/chat-attachment-drop');
const _shot = ValueKey('mac-relay-capture');
const _chat = {
  'title': 'Draft review',
  'draft': '手机草稿',
  'anchor': 'm2',
  'messages': [
    {'id': 'm1', 'role': 'user', 'text': 'Does the handoff keep this draft?'},
    {
      'id': 'm2',
      'role': 'assistant',
      'text': 'Compare the text on both devices.'
    },
  ],
};
const _directory = {
  'items': [
    {'id': 'folder', 'name': 'Attachments', 'directory': true},
    {'id': 'file', 'name': 'notes.txt', 'directory': false, 'size': 3},
  ],
  'truncated': true,
};
const _bytes = {'name': 'notes.txt', 'data': 'YWJj'};
const _tasks = {
  'items': [
    {'id': 't', 'title': 'Review report', 'state': 'running'},
    {'id': 't2', 'title': 'Write a summary', 'state': 'idle'},
  ]
};
const _sessions = {
  'sessions': [
    {'id': 'pty', 'label': 'PTY 1'},
    {'id': 'pty2', 'label': 'PTY 2'}
  ]
};
const _peers = [
  {'id': 'a', 'name': 'Pixel', 'connected': true},
  {'id': 'b', 'name': 'Other phone', 'connected': true}
];
const _snapshot = {
  'deviceId': 'a',
  'v': 1,
  'snapshotId': _token,
  'remainingMs': 300000,
  'rows': [
    {
      'kind': 'bot',
      'title': 'Writer',
      'id': 'bot',
      'botId': 'bot',
      'busy': false,
      'unread': false
    },
    {
      'kind': 'thread',
      'title': 'Draft review',
      'id': 'thread',
      'botId': 'bot',
      'busy': false,
      'unread': false
    },
  ]
};
Map<String, Object?> _ok(Map body) => {'v': 1, 'status': 'ok', 'body': body};
Finder _key(String id) => find.byKey(ValueKey('relay-$id'));

class _Harness {
  _Harness(this.t);
  final WidgetTester t;
  final requests = <Map>[];
  final index = <(String, String, List<String>)>[];
  final drops = <MethodCall>[];
  final reads = <Map>[];
  bool paired = true;
  bool granted = true;
  Object? ack = const {'v': 1, 'id': _ticket};
  Object? result;
  Object? picked;
  Object? saved;
  final clipCalls = <MethodCall>[];
  List<String> get kinds => requests.map((r) => r['kind'] as String).toList();

  Future<void> show(
      {String? section,
      String? query,
      double scale = 1,
      double width = 1100}) async {
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(mozeFrontendChannel, (call) async {
      final args = call.arguments as Map?;
      switch (call.method) {
        case 'getPhoneAccessState':
          return {
            'supported': true,
            'enabled': true,
            'tls': true,
            'pairedPhones': paired ? _peers : [_peers.last]
          };
        case 'getPairedPhoneSnapshot':
          return granted && args!['id'] == 'a' ? _snapshot : null;
        case 'getPhoneRelayState':
          return {'v': 1, 'deviceId': args!['id'], 'connected': true};
        case 'requestPhoneRelay':
          requests.add(args!);
          return ack;
        case 'readPhoneRelay':
          reads.add(args!);
          return result;
        case 'pickPhoneRelayFile':
          return picked;
        case 'savePhoneRelayFile':
          saved = args;
          return true;
        default:
          fail('Unexpected channel call: ${call.method}');
      }
    });
    messenger.setMockMethodCallHandler(_drop, (call) async {
      drops.add(call);
      return null;
    });
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method.startsWith('Clipboard.')) clipCalls.add(call);
      if (call.method == 'Clipboard.getData') return {'text': 'Mac preview'};
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(mozeFrontendChannel, null);
      messenger.setMockMethodCallHandler(_drop, null);
      messenger.setMockMethodCallHandler(SystemChannels.platform, null);
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    t.view.physicalSize = Size(width, 860);
    t.view.devicePixelRatio = 1;
    if (Platform.environment['MOZE_MAC_RELAY_CAPTURE'] != null) {
      await t.runAsync(() async {
        for (final family in ['GoogleSans', 'NotoSansSC']) {
          await (FontLoader(family)
                ..addFont(rootBundle.load('assets/fonts/$family-Variable.ttf')))
              .load();
        }
      });
    }
    await t.pumpWidget(RepaintBoundary(
        key: _shot,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: buildMozeTheme(Brightness.light,
              amoled: false, platform: TargetPlatform.macOS),
          builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(scale)),
              child: child!),
          home: PairedPhoneWorkspace(
              initialDeviceId: 'a',
              initialAction: section,
              initialQuery: query,
              onIndexShared: (id, scope, titles) =>
                  index.add((id, scope, titles)),
              onManageDevices: () {}),
        )));
    await t.pumpAndSettle();
    expect(requests, isEmpty);
  }

  Future<void> screenshot(String name) async {
    final folder = Platform.environment['MOZE_MAC_RELAY_CAPTURE'];
    if (folder == null) return;
    final layer = t.renderObject<RenderRepaintBoundary>(find.byKey(_shot));
    await t.runAsync(() async {
      final image = await layer.toImage(pixelRatio: 1.5);
      try {
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        await File('$folder/mac-relay-$name.png')
            .writeAsBytes(data!.buffer.asUint8List());
      } finally {
        image.dispose();
      }
    });
  }

  Future<void> tap(Finder f, {bool settle = true}) async {
    await t.ensureVisible(f);
    await t.pump();
    await t.tap(f);
    await t.pump();
    if (settle) await t.pumpAndSettle();
  }

  Future<void> press(String id, {bool settle = true}) =>
      tap(_key(id), settle: settle);
  Future<void> enter(String text) async {
    await t.enterText(_key('editor'), text);
    await t.pumpAndSettle();
  }

  Future<void> close() async {
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  }
}

void main() {
  testWidgets(
      'Assistant → shared thread → explicit Handoff, CAS draft, one send only',
      (t) async {
    final h = _Harness(t);
    await h.show();
    await h.tap(find.text('Writer'));
    await h.tap(find.text('Draft review'));
    expect(h.requests, isEmpty);
    h.result = _ok(_chat);
    await h.press('read-chat');
    expect(h.requests.single, {
      'id': 'a',
      'kind': 'chat.read',
      'body': {'botId': 'bot', 'threadId': 'thread'}
    });
    expect(h.reads.single, {'id': 'a', 'requestId': _ticket});
    expect(find.text('手机草稿'), findsOneWidget);
    expect(find.text('Compare the text on both devices.'), findsOneWidget);
    await h.press('anchor');
    await h.screenshot('chat');
    await h.enter('中文草稿');
    h.result = _ok({'saved': true});
    await h.press('save-draft');
    expect(h.requests.last['body'], {
      'botId': 'bot',
      'threadId': 'thread',
      'text': '中文草稿',
      'expectedDraft': '手机草稿'
    });
    final receipt = Completer<Object?>();
    h.result = receipt.future;
    await h.press('send', settle: false);
    await t.tap(_key('send'));
    await t.enterText(_key('editor'), 'Next message');
    await t.pump();
    receipt.complete(_ok({'accepted': true}));
    await t.pumpAndSettle();
    expect(find.text('Next message'), findsOneWidget);
    expect(h.kinds, ['chat.read', 'chat.draft', 'chat.send']);
    expect(h.requests.last['body'],
        {'botId': 'bot', 'threadId': 'thread', 'text': '中文草稿'});
    await h.close();
  });

  testWidgets(
      'Anchor and file handoff require independent approvals and never send a model message',
      (t) async {
    final h = _Harness(t);
    await h.show();
    await h.tap(find.text('Draft review'));
    h.result = _ok(_chat);
    await h.press('read-chat');
    h.result = _ok({'saved': true});
    await h.tap(find.byKey(const ValueKey(('relay-resume', 'm1'))));
    expect(h.requests.last['body'],
        {'botId': 'bot', 'threadId': 'thread', 'messageId': 'm1'});
    h.picked = _bytes;
    await h.press('pick-chat');
    expect(h.kinds, ['chat.read', 'chat.anchor']);
    expect(find.text('notes.txt'), findsOneWidget);
    await h.press('attach');
    expect(h.kinds, ['chat.read', 'chat.anchor', 'chat.attach']);
    expect(h.requests.last['body'],
        {'botId': 'bot', 'threadId': 'thread', ..._bytes});
    expect(find.text('手机草稿'), findsOneWidget);
    await h.close();
  });

  testWidgets(
      'Changed snapshot invalidates the action before sending the request',
      (t) async {
    final h = _Harness(t);
    await h.show();
    await h.tap(find.text('Draft review'));
    h.granted = false;
    await h.press('read-chat');
    expect(h.requests, isEmpty);
    expect(find.text('The shared list has changed'), findsOneWidget);
    await h.close();
  });

  testWidgets(
      'Pending only polls, denied or malformed receipt never clears the draft',
      (t) async {
    final h = _Harness(t);
    await h.show();
    await h.tap(find.text('Draft review'));
    h.result = _ok(_chat);
    await h.press('read-chat');
    await h.enter('Edited');
    h.result = {'v': 1, 'status': 'pending', 'body': {}};
    await h.press('send', settle: false);
    h.result = {
      'v': 1,
      'status': 'denied',
      'body': {'error': 'private error'}
    };
    await t.pump(const Duration(milliseconds: 1200));
    await t.pumpAndSettle();
    expect(h.kinds, ['chat.read', 'chat.send']);
    expect(h.reads.length, 3);
    expect(find.textContaining('private error'), findsNothing);
    expect(find.text('Edited'), findsOneWidget);
    h.result = _ok({'accepted': false});
    await h.press('send');
    expect(find.text('Edited'), findsOneWidget);
    h.ack = {'v': 1, 'id': 'invalid'};
    await h.press('send');
    expect(h.reads.length, 4);
    expect(find.text('Edited'), findsOneWidget);
    await h.close();
  });

  testWidgets(
      'A late feed from a previous peer cannot populate results or the command index',
      (t) async {
    final h = _Harness(t);
    await h.show(section: 'tasks');
    final wait = Completer<Object?>();
    h.result = wait.future;
    await h.press('feed', settle: false);
    await h.tap(find.text('Other phone'));
    wait.complete(_ok(_tasks));
    await t.pumpAndSettle();
    expect(find.text('Review report'), findsNothing);
    expect(h.index.every((row) => row.$3.isEmpty), isTrue);
    expect(h.requests.single['id'], 'a');
    await h.close();
  });

  testWidgets(
      'Opted-in read-only follow stops on revocation; index is restricted to titles',
      (t) async {
    final h = _Harness(t);
    await h.show(section: 'tasks', query: 'report');
    h.result = _ok(_tasks);
    await h.press('watch');
    expect(h.index.last.$1, 'a');
    expect(h.index.last.$2, 'tasks');
    expect(h.index.last.$3, ['Review report', 'Write a summary']);
    expect(find.text('Review report'), findsOneWidget);
    expect(find.text('Write a summary'), findsNothing);
    await t.pump(const Duration(seconds: 3));
    await t.pumpAndSettle();
    expect(h.kinds, ['task.list', 'task.list']);
    h.paired = false;
    await t.pump(const Duration(seconds: 5));
    await t.pumpAndSettle();
    expect(find.text('Review report'), findsNothing);
    expect(h.index.last.$3, isEmpty);
    await t.pump(const Duration(seconds: 6));
    expect(h.kinds, ['task.list', 'task.list']);
    await h.close();
  });

  testWidgets(
      'No implicit clipboard reads or writes; both directions have an explicit preview',
      (t) async {
    final h = _Harness(t);
    await h.show(section: 'clipboard');
    // EditableText checks only format availability for its Paste menu.
    expect(
        h.clipCalls.every((c) => c.method == 'Clipboard.hasStrings'), isTrue);
    await h.press('paste');
    expect(h.requests, isEmpty);
    expect(find.text('Mac preview'), findsOneWidget);
    h.result = _ok({'accepted': true});
    await h.press('offer');
    expect(h.requests.single['body'], {'text': 'Mac preview'});
    h.result = _ok({'text': 'Phone preview'});
    await h.press('read-clipboard');
    expect(
        h.clipCalls.map((c) => c.method), isNot(contains('Clipboard.setData')));
    await h.press('copy');
    expect(h.clipCalls.where((c) => c.method == 'Clipboard.getData').length, 1);
    expect(
        h.clipCalls
            .singleWhere((c) => c.method == 'Clipboard.setData')
            .arguments,
        {'text': 'Phone preview'});
    expect(h.kinds, ['clipboard.offer', 'clipboard.read']);
    await h.close();
  });

  testWidgets(
      'Save only matching file, upload to the explicit folder; truncated lists remain usable',
      (t) async {
    final h = _Harness(t);
    await h.show(section: 'files');
    h.result = _ok(_directory);
    await h.press('browse');
    expect(h.index.last.$3, ['Attachments', 'notes.txt']);
    expect(h.index.last.$2, 'files');
    await h.screenshot('files');
    h.result = _ok({..._bytes, 'name': '../notes.txt'});
    await h.tap(find.text('notes.txt'));
    expect(_key('save-file'), findsNothing);
    h.result = _ok(_bytes);
    await h.tap(find.text('notes.txt'));
    expect(h.saved, isNull);
    await h.press('save-file');
    expect(h.saved, _bytes);
    h.result = _ok({'items': []});
    await h.tap(find.text('Attachments'));
    expect(h.requests.last['body'], {'folderId': 'folder'});
    h.picked = _bytes;
    await h.press('pick');
    expect(h.kinds, isNot(contains('file.write')));
    h.result = _ok({'saved': true, 'name': 'notes (2).txt'});
    await h.press('upload');
    expect(h.requests.last, {
      'id': 'a',
      'kind': 'file.write',
      'body': {..._bytes, 'folderId': 'folder'}
    });
    expect(h.index.last.$3, ['Attachments', 'notes.txt']);
    await h.close();
  });

  testWidgets(
      'Phone photo requires a click, JPEG envelope, then a separate Mac save',
      (t) async {
    final h = _Harness(t);
    await h.show(section: 'files');
    h.result = _ok(_bytes);
    await h.press('camera');
    expect(_key('save-file'), findsNothing);
    const jpg = {'name': 'test.jpg', 'data': '/9j/2QH/2Q=='};
    h.result = _ok(jpg);
    await h.press('camera');
    expect(h.requests.last, {'kind': 'photo.capture', 'id': 'a', 'body': {}});
    expect(h.saved, isNull);
    await h.press('save-file');
    expect(h.saved, jpg);
    await h.close();
  });

  testWidgets(
      'Finder drop stages one approved inert file only; rejects old token and local paths',
      (t) async {
    final h = _Harness(t);
    await h.show(section: 'files');
    final arm = h.drops.lastWhere((e) => e.method == 'arm').arguments as Map;
    expect(arm['stageForPhone'], isTrue);
    final firstTarget = t.getCenter(_key('pick'));
    Future<bool> event(String method, String id, {List<Object>? files}) async {
      // A failure inserts a status label above the target. Finder sends
      // updated coordinates on a new drop, not the previous location.
      final target = method == 'authorize' || _key('pick').evaluate().isNotEmpty
          ? t.getCenter(_key('pick'))
          : firstTarget;
      bool? approved;
      final message = MethodCall(method, {
        'token': (h.drops.lastWhere((e) => e.method == 'arm').arguments
            as Map)['token'],
        'request': id,
        'x': target.dx,
        'y': target.dy,
        if (files != null) 'files': files
      });
      await t.binding.defaultBinaryMessenger.handlePlatformMessage(
          _drop.name, _drop.codec.encodeMethodCall(message), (data) {
        if (data != null) approved = _drop.codec.decodeEnvelope(data) == true;
      });
      await t.pump();
      return approved == true;
    }

    expect(await event('authorize', 'a'), isTrue);
    expect(
        await event('deliver', 'a', files: [
          {'kind': 'file', 'path': '/fake'}
        ]),
        isFalse);
    expect(await event('authorize', 'b'), isTrue);
    expect(await event('recheck', 'b'), isTrue);
    expect(await event('deliver', 'b', files: [_bytes]), isTrue);
    expect(find.text('notes.txt'), findsOneWidget);
    expect(h.requests, isEmpty);
    expect(await event('deliver', 'b', files: [_bytes]), isFalse);
    expect(h.requests, isEmpty);
    await h.close();
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets(
      'Terminal shows approved text only; switching cannot retarget a pending input',
      (t) async {
    final h = _Harness(t);
    await h.show(section: 'terminal');
    h.result = _ok(_sessions);
    await h.press('sessions');
    h.result = _ok({..._sessions, 'text': 'Synthetic output'});
    await h.tap(find.text('PTY 1'));
    expect(h.requests.last['body'], {'sessionId': 'pty'});
    expect(find.text('Synthetic output'), findsOneWidget);
    await h.enter('示例');
    await h.tap(find.text('PTY 2'));
    expect(h.kinds, ['terminal.read', 'terminal.read']);
    h.result = _ok({'accepted': true});
    await h.press('input');
    expect(h.requests.last, {
      'kind': 'terminal.input',
      'id': 'a',
      'body': {'sessionId': 'pty', 'text': '示例'}
    });
    await h.close();
  });

  testWidgets(
      'Only real pending approvals expose the decision and preserve the review hash',
      (t) async {
    final h = _Harness(t);
    await h.show(section: 'notices');
    final hash = 'a' * 64;
    h.result = _ok({
      'items': [
        {
          'id': 'r1',
          'state': 'approval',
          'title': 'Review requested',
          'botId': 'bot',
          'threadId': 'thread',
          'reviewedSha256': hash
        },
        {
          'id': 'r2',
          'state': 'read',
          'title': 'Closed',
          'botId': 'bot',
          'threadId': 'thread'
        },
      ]
    });
    await h.press('feed');
    expect(_key('allow-r2'), findsNothing);
    await h.screenshot('notices');
    h.result = _ok({'accepted': true});
    await h.press('deny-r1');
    expect(h.requests.last['body'], {
      'botId': 'bot',
      'threadId': 'thread',
      'requestId': 'r1',
      'decision': 'deny',
      'reviewedSha256': hash
    });
    expect(_key('deny-r1'), findsNothing);
    await h.close();
  });

  testWidgets(
      '320dp / 200% scale fits the action panel; stale data expires even without a new request',
      (t) async {
    final h = _Harness(t);
    await h.show(section: 'files', width: 320, scale: 2);
    h.result = _ok(_directory);
    await h.press('browse');
    expect(t.takeException(), isNull);
    await t.pump(const Duration(minutes: 5, seconds: 1));
    await t.pumpAndSettle();
    expect(find.text('notes.txt'), findsNothing);
    await h.close();
  });
}
