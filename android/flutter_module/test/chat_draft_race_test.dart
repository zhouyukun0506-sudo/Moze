import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/main.dart';

const channel = MethodChannel('com.openmausbot.android/frontend');
const oldFile = {
  'kind': 'file',
  'name': 'old.txt',
  'path': '/old.txt',
  'id': 'old'
};
const newFile = {
  'kind': 'file',
  'name': 'new.txt',
  'path': '/new.txt',
  'id': 'new'
};

class Harness {
  final ack = Completer<Object?>();
  final calls = <MethodCall>[];
  final texts = <String, String>{};
  final files = <String, List>{};
  Completer<String>? lateText;
  Completer<void>? slowWrite;
  Object? created = 'b';
  String workspace = 'local';

  // Native 501 secure store contract. A write must match both the paired
  // workspace and its last observed revision, including after a rapid switch.
  final _outboxes = <String, ({String revision, String value})>{};
  final _storageIds = <String, String>{};
  int _version = 0;
  Object _outbox(MethodCall call, Map args) {
    final raw = Map<String, String>.from(args['scope'] as Map);
    if (raw['grantId'] != 'paired-mac' || raw['deviceId'] != workspace ||
        workspace == 'local') {
      throw PlatformException(code: 'wrong_scope');
    }
    final name = jsonEncode([raw['deviceId'], raw['grantId'], raw['botId'], raw['threadId']]);
    final id = _storageIds.putIfAbsent(name,
        () => (_storageIds.length+1).toRadixString(16).padLeft(64, '0'));
    final record = _outboxes[name];
    if (call.method == 'readRelayOutbox') {
      return {'storageId': id, 'rev': record?.revision ?? '', 'value': record?.value};
    }
    if (args['storageId'] != id || args['expected'] != (record?.revision ?? '') ||
        !args.containsKey('value')) {
      throw PlatformException(code: 'revision_changed');
    }
    final value = args['value'];
    if (value == null) {
      _outboxes.remove(name);
      return '';
    }
    if (value is! String || jsonDecode(value)['storageId'] != id ||
        utf8.encode(value).length > 262144) {
      throw PlatformException(code: 'invalid_record');
    }
    final revision = (++_version).toRadixString(16).padLeft(64, '0');
    _outboxes[name] = (revision: revision, value: value);
    return revision;
  }

  Future<Object?> onCall(MethodCall call) async {
    calls.add(call);
    final args = call.arguments is Map ? call.arguments as Map : const {};
    final thread = args['threadId'] ?? 'a';
    final id = "${args['draftWorkspace']}/$thread";
    switch (call.method) {
      case 'readRelayOutbox':
      case 'writeRelayOutbox':
        return _outbox(call, args);
      case 'getActiveWorkspace':
        return workspace == 'local'
            ? {'mode': 'local'}
            : {'mode': 'mac', 'id': workspace};
      case 'getChatSnapshot':
        return {
          'ownerName': 'Scout',
          'threadId': thread,
          'threads': [
            {'threadId': 'a', 'title': 'Alpha'},
            {'threadId': 'b', 'title': 'Beta'}
          ],
          'messages': [],
          'busy': false,
        };
      case 'getChatDraft':
        if (lateText != null && thread == 'a') return lateText!.future;
        return texts[id] ?? '';
      case 'getChatAttachmentsDraft':
        return files[id] ?? [];
      case 'saveChatDraft':
        if (args['text'] == 'submitted' && slowWrite != null) {
          await slowWrite!.future;
        }
        texts[id] = args['text'];
        return null;
      case 'saveChatAttachmentsDraft':
        files[id] = args['attachments'];
        return null;
      case 'pickChatAttachments':
        return [newFile];
      case 'sendChatMessage':
        return ack.future;
      case 'createChatThread':
        return created;
      default:
        return null;
    }
  }

  int get sends => calls.where((c) => c.method == 'sendChatMessage').length;

  Future<void> mount(WidgetTester t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(500, 980);
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, onCall);
    addTearDown(() => t.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null));
    await t.pumpWidget(
        const MaterialApp(home: FlutterChatPage(botId: 'bot', threadId: 'a')));
    await t.pump();
    await t.pump(const Duration(milliseconds: 450));
    await t.pump();
  }

  Future<void> type(WidgetTester t, String text) async {
    await t.enterText(find.byType(TextField).first, text);
    await t.pump();
  }

  Future<void> send(WidgetTester t) async {
    await t.tap(find.byTooltip('Send'));
    await t.pump();
  }

  Future<void> switchToB(WidgetTester t) async {
    await t.tap(find.byKey(const ValueKey('chat-toolbar-threads')));
    await t.pump();
    await t.pump(const Duration(milliseconds: 450));
    await t.pump();
    await t.tap(find.text('Beta').last);
    await t.pump();
    await t.pump(const Duration(milliseconds: 450));
    await t.pump();
  }

  Future<void> flush(WidgetTester t) async {
    await t.pump(const Duration(milliseconds: 400));
    await t.pump();
  }
}

void main() {
  testWidgets('a delayed write finishes before clearing an acknowledged draft',
      (t) async {
    final h = Harness()..slowWrite = Completer<void>();
    await h.mount(t);
    await h.type(t, 'submitted');
    await h.send(t);
    h.ack.complete({'messageId': 'ack'});
    await h.flush(t);
    expect(h.calls.where((c) => c.method == 'saveChatDraft').length, 1);
    h.slowWrite!.complete();
    await h.flush(t);
    expect(h.texts, {'local/a': ''});
    expect(h.sends, 1);
  });

  testWidgets(
      'an attachment-only send preserves text entered during the request',
      (t) async {
    final h = Harness();
    h.files['local/a'] = [oldFile];
    await h.mount(t);
    await h.send(t);
    await h.type(t, 'new');
    h.ack.complete({'messageId': 'ack'});
    await h.flush(t);
    expect(h.texts, {'local/a': 'new'});
    expect(h.files['local/a'], isEmpty);
    expect(h.sends, 1);
  });

  testWidgets('retyping identical text creates a distinct revision', (t) async {
    final h = Harness();
    await h.mount(t);
    await h.type(t, 'same');
    await h.send(t);
    await h.type(t, '');
    await h.type(t, 'same');
    h.ack.complete({'messageId': 'ack'});
    await h.flush(t);
    expect(find.text('same'), findsOneWidget);
    expect(h.texts, {'local/a': 'same'});
    expect(h.sends, 1);
  });

  testWidgets('ack removes only submitted files, preserves subsequent typing',
      (t) async {
    final h = Harness();
    h.files['local/a'] = [oldFile];
    await h.mount(t);
    await h.type(t, 'sent');
    await h.send(t);
    expect(h.sends, 1);
    await h.type(t, 'next');
    await t.tap(find.byTooltip('Attachments and options'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 450));
    await t.pump();
    await t.tap(find.text('Photos'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 450));
    await t.pump();
    h.ack.complete({'messageId': 'ack'});
    await h.flush(t);
    expect(find.text('next'), findsOneWidget);
    expect(h.texts['local/a'], 'next');
    expect(h.files['local/a'], [newFile]);
    expect(h.sends, 1);
  });
  testWidgets('late ack cannot clear the next conversation', (t) async {
    final h = Harness();
    h.texts['local/b'] = 'stored B';
    await h.mount(t);
    await h.type(t, 'sent A');
    await h.send(t);
    await h.switchToB(t);
    expect(find.text('stored B'), findsOneWidget);
    await h.type(t, 'unsent B');
    h.ack.complete({'queued': true});
    await h.flush(t);
    expect(h.texts['local/b'], 'unsent B');
    expect(find.text('unsent B'), findsOneWidget);
    expect(h.sends, 1);
  });
  testWidgets(
      'dispose flushes latest text to original workspace before a late ack',
      (t) async {
    final h = Harness()..workspace = 'macA';
    await h.mount(t);
    await h.type(t, 'first');
    await h.send(t);
    await h.type(t, 'keep');
    h.workspace = 'macB';
    await t.pumpWidget(const SizedBox.shrink());
    h.ack.complete({'messageId': 'ack'});
    await h.flush(t);
    expect(h.texts, {'mac:macA/a': 'keep'});
    expect(h.sends, 1);
    expect(t.takeException(), isNull);
  });
  testWidgets(
      'typing then deleting blocks a stale restore, untouched empty field never overwrites storage',
      (t) async {
    final h = Harness()..lateText = Completer<String>();
    await h.mount(t);
    expect(h.texts, isEmpty);
    await h.type(t, 'typed');
    await h.type(t, '');
    h.lateText!.complete('stale');
    await h.flush(t);
    expect(find.text('stale'), findsNothing);
    expect(h.texts, {'local/a': ''});
  });
  testWidgets('old read is ignored after a switch even when target is empty',
      (t) async {
    final h = Harness()..lateText = Completer<String>();
    h.files['local/a'] = [oldFile];
    await h.mount(t);
    await h.switchToB(t);
    h.lateText!.complete('old');
    await h.flush(t);
    expect(find.text('old'), findsNothing);
    expect(find.text('old.txt'), findsNothing);
    expect(h.texts, isEmpty);
  });
  testWidgets(
      'changing workspace blocks send, preserves pending text in the original namespace',
      (t) async {
    final h = Harness();
    await h.mount(t);
    await h.type(t, 'private');
    h.workspace = 'other';
    await h.send(t);
    await h.flush(t);
    expect(h.sends, 0);
    expect(h.texts, {'local/a': 'private'});
  });
  testWidgets('failed send keeps the draft and never retries', (t) async {
    final h = Harness();
    await h.mount(t);
    await h.type(t, 'pending');
    await h.send(t);
    h.ack.completeError(PlatformException(code: 'offline'));
    await h.flush(t);
    expect(find.text('pending'), findsOneWidget);
    expect(h.texts, {'local/a': 'pending'});
    expect(h.sends, 1);
  });
  testWidgets(
      'unchanged text is cleared after success and cannot be resurrected by the debounce',
      (t) async {
    final h = Harness();
    await h.mount(t);
    await h.type(t, 'submitted');
    await h.send(t);
    h.ack.complete({'messageId': 'ack'});
    await h.flush(t);
    expect(h.texts, {'local/a': ''});
    expect(find.text('submitted'), findsNothing);
    expect(h.sends, 1);
  });
  for (final response in <Object>[
    'b',
    {'threadId': 'b'},
    {
      'task': {'threadId': 'b'}
    }
  ]) {
    testWidgets('new thread with response $response preserves both drafts',
        (t) async {
      final h = Harness()..created = response;
      h.texts['local/b'] = 'B';
      await h.mount(t);
      await h.type(t, 'A');
      await t.tap(find.byKey(const ValueKey('chat-toolbar-new-thread')));
      await t.pump();
      await t.pump(const Duration(milliseconds: 450));
      await t.pump();
      await h.flush(t);
      expect(find.text('B'), findsOneWidget);
      expect(h.texts, {'local/a': 'A', 'local/b': 'B'});
      expect(h.sends, 0);
    });
  }
}
