import 'dart:async';

import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/core/moze_bridge.dart';
import 'package:openmausbot_flutter/widgets/phone_relay_page.dart';
import 'package:openmausbot_flutter/workspace_scope.dart';

const _mac = <String, Object?>{
  'id': 'mac-A',
  'deviceId': 'phone-B',
  'label': 'Studio Mac',
  'online': true,
  'state': 'connected',
  'pairedAt': 1234,
  'tls': true,
};
const _target = {'botId': 'bot-41', 'threadId': 'chat-52'};
const _chat = {..._target, 'text': '中文 [note](https://example.invalid)'};

String _id(int n) => 'd7a4434a-1cc0-4790-807b-${n.toString().padLeft(12, '0')}';

Map<String, Object?> _request(int n, String kind,
        [Map<String, Object?> body = const {}]) =>
    {
      'id': _id(n),
      'kind': kind,
      'remainingMs': 90000,
      'body': body,
    };

class _Fixture {
  _Fixture(this.t) {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(mozeFrontendChannel, _call);
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      messenger.setMockMethodCallHandler(mozeFrontendChannel, null);
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
  }

  final WidgetTester t;
  int epoch = 1;
  bool local = true;
  int releases = 0;
  final queue = <FutureOr<Map?>>[];
  final calls = <MethodCall>[];
  final executed = <(String, String, String, Map)>[];
  final finished = <Map>[];
  Object? confirm = true;
  Object? ack = {'v': 1, 'accepted': true};
  Object? disconnected = true;
  String device = 'phone-B';
  bool grantEnabled = false;
  bool grantPaused = false;
  bool failPoll = false;
  Future<Map> Function()? action;

  int count(String method) => calls.where((m) => m.method == method).length;
  Future<Object?> _call(MethodCall call) async {
    calls.add(call);
    if (call.method == 'getActiveWorkspace') {
      return {
        'mode': local ? 'local' : 'mac',
        'id': local ? null : 'mac-A',
        'workspaceEpoch': epoch
      };
    }
    final args = call.arguments as Map;
    expectSync(args['id'], 'mac-A');
    switch (call.method) {
      case 'getPhoneCollaboration':
        return {
          'peerId': args['id'],
          'enabled': grantEnabled,
          'running': grantEnabled && !grantPaused,
          'paused': grantEnabled && grantPaused,
          'online': false,
          'expiresAt': grantEnabled
              ? DateTime.now()
                  .add(const Duration(hours: 1))
                  .millisecondsSinceEpoch
              : 0,
          'scopes': grantEnabled ? <String>['chat'] : <String>[],
        };
      case 'pollPhoneRelay':
        if (failPoll) {
          throw PlatformException(
              code: 'phone_relay', message: 'fixture poll failure');
        }
        return {
          'v': 1,
          'deviceId': device,
          'request': queue.isEmpty ? null : await queue.removeAt(0),
        };
      case 'confirmPhoneRelay':
        return confirm;
      case 'finishPhoneRelay':
        finished.add(args);
        return ack;
      case 'closePhoneRelay':
        return true;
      case 'disconnectPhoneRelay':
        return disconnected;
      default:
        throw StateError(call.method);
    }
  }

  Future<void> show(
      {Map<String, Object?> mac = _mac, bool compact = false}) async {
    if (compact) {
      t.view.physicalSize = const Size(320, 600);
      t.view.devicePixelRatio = 1;
    }
    await t.pumpWidget(MaterialApp(
      theme: ThemeData(platform: TargetPlatform.android),
      builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(compact ? 2 : 1)),
          child: child!),
      home: PhoneRelayPage(
        computer: mac,
        onClose: () => releases++,
        onApprove: (macId, id, kind, body) async {
          executed.add((macId, id, kind, body));
          return action == null ? {'ok': true} : await action!();
        },
      ),
    ));
    await t.pumpAndSettle();
  }

  Future<void> tap(String key) async {
    final target = find.byKey(ValueKey('relay-$key'));
    await t.ensureVisible(target);
    await t.pumpAndSettle();
    await t.tap(target);
    await t.pumpAndSettle();
  }

  Future<void> tick(
      [Duration delay = const Duration(milliseconds: 1550)]) async {
    await t.pump(delay);
    await t.pumpAndSettle();
  }

  Future<void> dispose() async {
    await t.pumpWidget(const SizedBox.shrink());
    await t.pump();
  }
}

void main() {
  testWidgets('manual media, direct file, search and idempotency ids remain disclosed and foreground-only', (t) async {
    final client = 'moze_${'a' * 64}';
    final f = _Fixture(t)..queue.addAll([
      _request(90, 'photo.recent'),
      _request(91, 'chat.photo', {..._target, 'photoId': _id(77), 'text':'', 'clientId':client}),
      _request(92, 'chat.file', {..._target, 'name':'example.txt','data':'YWJj','text':'ok','clientId':client}),
      _request(93, 'search.read', {'query':'sample'}),
      _request(94, 'chat.send', {..._chat,'clientId':client}),
    ]);
    await f.show(compact:true);
    for (final kind in ['photo.recent','chat.photo','chat.file','search.read','chat.send']) {
      expect(find.byKey(const ValueKey('relay-read-minute')), findsNothing);
      if (kind == 'chat.file') expect(find.text('example.txt'), findsOneWidget);
      if (kind == 'search.read') expect(find.text('sample'), findsOneWidget);
      if (kind == 'chat.send') expect(find.text(client), findsOneWidget);
      await f.tap('allow');
      expect(f.executed.last.$3, kind);
      await f.tick();
    }
    expect(f.executed.length, 5);
    await f.dispose();
  });

  testWidgets('polls only while visible; a null request grants no access',
      (t) async {
    final f = _Fixture(t);
    await f.show();
    expect(find.text('Waiting for a Mac request'), findsOneWidget);
    expect(f.count('pollPhoneRelay'), 1);
    await f.tick();
    expect(f.count('pollPhoneRelay'), 2);
    expect(f.executed, isEmpty);
    await f.tap('stop');
    await f.tick(const Duration(minutes: 1));
    expect(f.count('pollPhoneRelay'), 2);
    expect(f.count('closePhoneRelay'), 1);
    expect(f.count('disconnectPhoneRelay'), 0);
    await f.dispose();
    expect(f.releases, 1);
  });

  testWidgets('an ended relay visit leaves durable phone access operable',
      (t) async {
    final f = _Fixture(t)
      ..failPoll = true
      ..grantEnabled = true
      ..grantPaused = true;
    await f.show();
    expect(find.text('Session closed'), findsOneWidget);
    expect(find.textContaining('fixture poll failure'), findsOneWidget);
    final resume = t.widget<OutlinedButton>(
        find.byKey(const ValueKey('grant-resume')));
    expect(resume.onPressed, isNotNull);
    await f.dispose();
  });

  testWidgets(
      'render exact target and inert text before consent, no ambient sends',
      (t) async {
    final f = _Fixture(t)..queue.add(_request(1, 'chat.send', _chat));
    await f.show(compact: true);
    expect(find.text(_chat['text']!), findsOneWidget);
    expect(find.text('chat-52'), findsOneWidget);
    expect(find.text('bot-41'), findsOneWidget);
    expect(find.byKey(const ValueKey('relay-read-minute')), findsNothing);
    await f.tick();
    expect(f.executed, isEmpty);
    expect(f.count('pollPhoneRelay'), 1);
    expect(f.count('confirmPhoneRelay'), 0);
    await f.tap('allow');
    expect(f.executed.single.$1, 'mac-A');
    expect(f.executed.single.$2, _id(1));
    expect(f.executed.single.$3, 'chat.send');
    expect(f.executed.single.$4, _chat);
    expect(f.finished.single, {
      'id': 'mac-A',
      'requestId': _id(1),
      'status': 'ok',
      'body': {'ok': true}
    });
    expect(f.count('confirmPhoneRelay'), 1);
    expect(t.takeException(), isNull);
    await f.dispose();
  });

  testWidgets('denial sends no payload, confirmation or local operation',
      (t) async {
    final f = _Fixture(t)..queue.add(_request(1, 'clipboard.read'));
    await f.show();
    await f.tap('deny');
    expect(f.finished.single,
        {'id': 'mac-A', 'requestId': _id(1), 'status': 'denied', 'body': {}});
    expect(f.executed, isEmpty);
    expect(f.count('confirmPhoneRelay'), 0);
    await f.dispose();
  });

  testWidgets(
      'all mutating and sensitive views are never granted a read window',
      (t) async {
    final requests = [
      _request(1, 'chat.read', _target),
      _request(2, 'chat.draft', {..._chat, 'expectedDraft': 'draft-x'}),
      _request(3, 'file.list'),
      {
        ..._request(4, 'file.read', {'fileId': 'handle'}),
        'fileLabel': 'report.txt'
      },
      {
        ..._request(5, 'file.write', {'data': 'YWJj', 'name': 'note.txt'}),
        'fileLabel': 'Work'
      },
      _request(6, 'clipboard.offer', {'text': 'hello'}),
      _request(7, 'clipboard.read'),
      _request(8, 'terminal.input', {'sessionId': 'a', 'text': 'note'}),
      _request(9, 'notice.decide',
          {..._target, 'requestId': 'req', 'decision': 'deny'}),
      _request(10, 'chat.anchor', {..._target, 'messageId': 'mark-71'}),
      _request(11, 'chat.attach', {..._target, 'name': 'relay.txt', 'data': 'YWJj'}),
    ];
    final f = _Fixture(t)..queue.addAll(requests);
    await f.show();
    for (var i = 0; i < requests.length; i++) {
      if (i > 0) await f.tick();
      expect(find.byKey(const ValueKey('relay-read-minute')), findsNothing);
      if (i == 1) expect(find.text('draft-x'), findsOneWidget);
      if (i == 3) expect(find.text('report.txt'), findsOneWidget);
      if (i == 9) expect(find.text('mark-71'), findsOneWidget);
      if (i == 10) expect(find.text('relay.txt'), findsOneWidget);
      if (i == 4) {
        expect(find.text('Work'), findsOneWidget);
        expect(find.text('3 B'), findsOneWidget);
        expect(find.text('YWJj'), findsNothing);
      }
      await f.tap('deny');
    }
    expect(f.finished.length, requests.length);
    expect(f.executed, isEmpty);
    await f.dispose();
  });

  testWidgets('lease replay and rapid duplicate taps never execute twice',
      (t) async {
    final wait = Completer<bool>();
    final f = _Fixture(t)
      ..confirm = wait.future
      ..queue.addAll([_request(1, 'task.list'), _request(1, 'task.list')]);
    await f.show();
    final allow =
        t.widget<FilledButton>(find.byKey(const ValueKey('relay-allow')));
    allow.onPressed!();
    allow.onPressed!();
    await t.pump();
    expect(f.executed, isEmpty);
    expect(f.count('confirmPhoneRelay'), 1);
    wait.complete(true);
    await t.pumpAndSettle();
    await f.tick();
    expect(f.executed.length, 1);
    expect(f.finished.length, 1);
    expect(f.count('closePhoneRelay'), 1);
    await f.dispose();
  });

  testWidgets(
      'reply after pause is never displayed, session does not silently resume',
      (t) async {
    final pending = Completer<Map>();
    final f = _Fixture(t)..queue.add(pending.future);
    await f.show();
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    pending.complete(_request(1, 'chat.send', _chat));
    await f.tick();
    expect(find.text('Session closed'), findsOneWidget);
    expect(find.text(_chat['text']!), findsNothing);
    expect(f.executed, isEmpty);
    expect(f.count('closePhoneRelay'), 1);
    expect(f.count('pollPhoneRelay'), 1);
    await f.dispose();
  });

  testWidgets('native photo review may briefly own focus but never publishes while inactive', (t) async {
    final finishCapture = Completer<Map>();
    final f = _Fixture(t)
      ..queue.add(_request(1, 'photo.capture'))
      ..action = (() => finishCapture.future);
    await f.show();
    await f.tap('allow');
    expect(f.executed.single.$3, 'photo.capture');
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await t.pump();
    expect(f.count('closePhoneRelay'), 0);
    finishCapture.complete({'name': 'fixture.jpg', 'data': '/9j/2Q=='});
    await t.pump(const Duration(milliseconds: 100));
    expect(f.finished, isEmpty);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pump(const Duration(milliseconds: 100));
    await t.pumpAndSettle();
    expect(f.finished.single['status'], 'ok');
    await f.dispose();
  });

  testWidgets('actual pause revokes a native permission review without receipt', (t) async {
    final finishDecision = Completer<Map>();
    final f = _Fixture(t)
      ..queue.add(_request(1, 'notice.decide', {..._target, 'requestId':'r1','decision':'deny'}))
      ..action = (() => finishDecision.future);
    await f.show();
    await f.tap('allow');
    expect(f.executed.single.$3, 'notice.decide');
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await t.pump();
    expect(f.count('closePhoneRelay'), 1);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    finishDecision.complete({'accepted': true});
    await t.pumpAndSettle();
    expect(f.finished, isEmpty);
    await f.dispose();
  });

  testWidgets('another route covers the page; all pending consent is revoked',
      (t) async {
    final f = _Fixture(t)..queue.add(_request(1, 'task.list'));
    await f.show();
    final navigator = Navigator.of(t.element(find.byType(PhoneRelayPage)));
    unawaited(navigator
        .push<void>(MaterialPageRoute(builder: (c) => const SizedBox())));
    await t.pumpAndSettle();
    navigator.pop();
    await t.pumpAndSettle();
    expect(find.text('Session closed'), findsOneWidget);
    expect(f.count('closePhoneRelay'), 1);
    await f.dispose();
  });

  testWidgets('workspace changed and back before approval refuses execution',
      (t) async {
    final f = _Fixture(t)..queue.add(_request(1, 'notice.list'));
    await f.show();
    final transition = WorkspaceScope.beginSwitch();
    WorkspaceScope.endSwitch(transition);
    await f.tap('allow');
    expect(f.executed, isEmpty);
    expect(f.count('confirmPhoneRelay'), 0);
    expect(f.count('closePhoneRelay'), 1);
    await f.dispose();
  });

  testWidgets('native workspace switch while confirming invalidates approval',
      (t) async {
    final pending = Completer<bool>();
    final f = _Fixture(t)
      ..confirm = pending.future
      ..queue.add(_request(1, 'chat.send', _chat));
    await f.show();
    await f.tap('allow');
    f.epoch++;
    pending.complete(true);
    await f.tick();
    expect(f.executed, isEmpty);
    expect(f.finished, isEmpty);
    expect(f.count('closePhoneRelay'), 1);
    await f.dispose();
  });

  testWidgets('same Mac repaired after approval drops late content and closes',
      (t) async {
    final pending = Completer<Map>();
    final f = _Fixture(t)
      ..action = (() => pending.future)
      ..queue.add(_request(1, 'clipboard.read'));
    await f.show();
    await f.tap('allow');
    expect(f.executed.length, 1);
    await f.show(mac: {..._mac, 'pairedAt': 1235});
    pending.complete({'text': 'private'});
    await f.tick();
    expect(f.finished, isEmpty);
    expect(find.text('private'), findsNothing);
    expect(f.count('closePhoneRelay'), 1);
    await f.dispose();
  });

  testWidgets('invalid local scope or peer fails before polling', (t) async {
    for (final invalid in [
      {..._mac, 'state': 'offline'},
      {..._mac, 'revoked': true},
      {..._mac, 'tls': false},
      {..._mac, 'deviceId': null},
      {..._mac, 'id': '../bad'},
      _mac,
    ]) {
      final f = _Fixture(t)..local = !identical(invalid, _mac);
      await f.show(mac: invalid);
      expect(f.count('pollPhoneRelay'), 0);
      expect(f.executed, isEmpty);
      await f.dispose();
    }
  });

  testWidgets(
      'unknown request, extra fields, malformed label, wrong phone, stale lease fail closed',
      (t) async {
    for (final raw in [
      _request(1, 'unknown'),
      _request(2, 'task.list', {'hidden': true}),
      {
        ..._request(3, 'file.read', {'fileId': 'file'}),
        'fileLabel': ''
      },
      _request(4, 'file.write', {'name': '../bad', 'data': 'YWJj'}),
      {..._request(5, 'chat.send', _chat), 'remainingMs': 0},
      {..._request(6, 'task.list'), 'fileLabel': 'forged'},
      _request(7, 'task.list'),
    ]) {
      final f = _Fixture(t)..queue.add(raw);
      if (raw['id'] == _id(7)) f.device = 'other-phone';
      await f.show();
      expect(find.text('Session closed'), findsOneWidget);
      expect(f.count('confirmPhoneRelay'), 0);
      expect(f.executed, isEmpty);
      await f.dispose();
    }
  });

  testWidgets('unresolved file handles cannot be approved, session can recover',
      (t) async {
    final f = _Fixture(t)
      ..queue.addAll([
        _request(1, 'file.read', {'fileId': 'file'}),
        _request(2, 'file.write',
            {'folderId': 'gone', 'name': 'note.txt', 'data': 'YWJj'}),
        _request(3, 'file.list', {'folderId': 'gone'}),
        _request(4, 'file.list'),
      ]);
    await f.show();
    for (var i = 0; i < 3; i++) {
      expect(find.byKey(const ValueKey('relay-allow')), findsNothing);
      expect(f.finished[i]['status'], 'failed');
      expect(f.finished[i]['body'], isEmpty);
      await f.tick();
    }
    expect(f.count('confirmPhoneRelay'), 0);
    expect(f.executed, isEmpty);
    expect(find.text('Phone workspace root'), findsOneWidget);
    await f.dispose();
  });

  testWidgets('expired and rejected confirmations never execute', (t) async {
    final f = _Fixture(t)
      ..queue.add({..._request(1, 'task.list'), 'remainingMs': 1500});
    await f.show();
    await f.tick(const Duration(seconds: 2));
    expect(find.text('Session closed'), findsOneWidget);
    expect(f.executed, isEmpty);
    await f.dispose();
    final g = _Fixture(t)
      ..confirm = false
      ..queue.add(_request(2, 'task.list'));
    await g.show();
    await g.tap('allow');
    expect(g.executed, isEmpty);
    expect(g.finished, isEmpty);
    await g.dispose();
  });

  testWidgets(
      'failed local operation never echoes error data; invalid ack is not retried',
      (t) async {
    final f = _Fixture(t)
      ..queue.add(_request(1, 'chat.send', _chat))
      ..action = (() async => throw StateError('private'))
      ..ack = {'v': 1, 'accepted': false};
    await f.show();
    await f.tap('allow');
    await f.tick(const Duration(minutes: 2));
    expect(f.executed.length, 1);
    expect(f.finished.single['status'], 'failed');
    expect(f.finished.single['body'], isEmpty);
    expect(find.textContaining('private'), findsNothing);
    expect(f.count('closePhoneRelay'), 1);
    expect(f.count('pollPhoneRelay'), 1);
    await f.dispose();
  });

  testWidgets('one-minute grant is opt-in, only same read kind, ends at 60s',
      (t) async {
    final f = _Fixture(t)
      ..queue.addAll([
        _request(1, 'task.list'),
        _request(2, 'task.list'),
        _request(3, 'task.list'),
        _request(4, 'notice.list'),
      ]);
    await f.show();
    await f.tap('allow');
    await f.tick();
    expect(f.executed.length, 1);
    await f.tap('read-minute');
    await f.tick();
    expect(f.executed.length, 3);
    await f.tick();
    expect(find.text('Share notification titles, read status, and approvals'), findsOneWidget);
    expect(f.executed.length, 3);
    await f.tap('deny');
    await f.tick(const Duration(seconds: 61));
    f.queue.add(_request(5, 'task.list'));
    await f.tick();
    expect(f.executed.length, 3);
    expect(find.text('Share phone tasks'), findsOneWidget);
    await f.dispose();
  });

  testWidgets(
      'exact terminal read scope and manual cancellation, no session crossover',
      (t) async {
    final f = _Fixture(t)
      ..queue.addAll([
        _request(1, 'terminal.read', {'sessionId': 'session-a'}),
        _request(2, 'terminal.read', {'sessionId': 'session-b'}),
        _request(3, 'terminal.read', {'sessionId': 'session-a'}),
      ]);
    await f.show();
    await f.tap('read-minute');
    await f.tick();
    expect(f.executed.length, 1);
    expect(find.text('session-b'), findsOneWidget);
    await f.tap('revoke-terminal.read');
    await f.tap('deny');
    await f.tick();
    expect(f.executed.length, 1);
    expect(find.text('session-a'), findsOneWidget);
    await f.dispose();
  });

  testWidgets(
      'revocation while confirming a recurring read fences the late ack',
      (t) async {
    final wait = Completer<bool>();
    final f = _Fixture(t)
      ..queue.addAll([_request(1, 'notice.list'), _request(2, 'notice.list')]);
    await f.show();
    await f.tap('read-minute');
    f.confirm = wait.future;
    await f.tick();
    await f.tap('revoke-notice.list');
    wait.complete(true);
    await t.pumpAndSettle();
    expect(f.executed.length, 1);
    expect(f.finished.length, 1);
    await f.dispose();
  });

  testWidgets('disconnect clears the remote queue only on explicit action',
      (t) async {
    final f = _Fixture(t)..queue.add(_request(1, 'task.list'));
    await f.show();
    await f.tap('disconnect');
    expect(f.count('disconnectPhoneRelay'), 1);
    expect(f.count('closePhoneRelay'), 1);
    expect(f.executed, isEmpty);
    expect(find.text('Mac queue cleared. Pairing retained.'), findsOneWidget);
    await f.dispose();
  });
}
