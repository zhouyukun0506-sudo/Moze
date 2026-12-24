import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/main.dart';

import 'chat_draft_race_test.dart' show Harness, channel;

class _Chat extends Harness {
  _Chat(this.id, {this.busy = false, this.room = false});
  final String id;
  final bool room;
  bool busy;
  String? foreign;
  final sent = <Map>[];
  final steers = <Map>[];
  final verified = <Map>[];
  FutureOr<Object?> steerReply;
  Object? verifyReply = const {'ok': true, 'state': 'absent'};
  final replies = <FutureOr<Object?>>[];

  @override
  Future<Object?> onCall(MethodCall call) async {
    final args = call.arguments is Map ? call.arguments as Map : const {};
    final thread = args['threadId'] ?? id;
    switch (call.method) {
      case 'getChatSnapshot':
        return {
          'threadId': thread,
          'botId': foreign ?? (room ? '' : 'scout'),
          'groupId': room ? 'room' : '',
          'ownerName': 'Scout',
          'threads': [
            {'threadId': id, 'title': 'Alpha'},
            {'threadId': 'b', 'title': 'Beta'}
          ],
          'messages': [],
          'busy': busy,
        };
      case 'steerQueuedChatMessage':
        steers.add(args);
        return steerReply;
      case 'verifyChatSend':
        verified.add(args);
        final reply = verifyReply;
        if (reply is PlatformException) throw reply;
        if (reply is MissingPluginException) throw reply;
        return reply;
      case 'sendChatMessage':
        sent.add(args);
        return replies.isEmpty
            ? {'ok': true, 'threadId': thread, 'message': {'id': 'sent'}}
            : replies.removeAt(0);
    }
    return super.onCall(call);
  }

  @override
  Future<void> mount(WidgetTester t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(500, 980);
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, onCall);
    addTearDown(() => t.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null));
    await t.pumpWidget(MaterialApp(
        home: FlutterChatPage(
            botId: room ? '' : 'scout',
            groupId: room ? 'room' : '',
            threadId: id)));
    await settle(t);
  }

  Future<void> settle(WidgetTester t) async {
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    await t.pump();
  }

  Future<void> menu(WidgetTester t) async {
    await t.tap(find.byTooltip('Attachments and options'));
    await settle(t);
  }

  void prompt(WidgetTester t) => t
      .widget<ChatEmptyWelcome>(find.byType(ChatEmptyWelcome))
      .onSelectPrompt('press');
}

void main() {
  setUp(resetMozeDeliveryStateForTesting);
  testWidgets('card refuses workspace drift and does not touch the draft', (t) async {
    final h = _Chat('workspace');
    await h.mount(t);
    await h.type(t, 'not sent');
    h.workspace = 'other';
    h.prompt(t);
    await h.settle(t);
    expect(h.sent, isEmpty);
    expect(find.text('not sent'), findsOneWidget);
    expect(find.byTooltip('Stop'), findsNothing);
  });
  testWidgets('card rejection restores idle and never sends a second call', (t) async {
    final h = _Chat('refusal');
    final answer = Completer<Object?>();
    h.replies.add(answer.future);
    await h.mount(t);
    await h.type(t, 'my draft');
    h.prompt(t);
    h.prompt(t);
    await h.settle(t);
    expect(h.sent, hasLength(1));
    answer.completeError(PlatformException(code: 'offline'));
    await h.settle(t);
    expect(find.byTooltip('Stop'), findsNothing);
    expect(find.byTooltip('Send'), findsOneWidget);
    expect(find.text('my draft'), findsOneWidget);
    expect(h.texts['local/${h.id}'], 'my draft');
    expect(h.sent, hasLength(1));
  });
  testWidgets('malformed and foreign receipts never consume text', (t) async {
    final h = _Chat('receipt');
    h.replies.addAll([{}, {'ok': true, 'threadId': 'foreign', 'message': {'id':'m'}}, {'queued':true,'queueId':''}, {'ok':false, 'messageId':'m'}]);
    await h.mount(t);
    await h.type(t, 'for me');
    for (var i=0; i<4; i++) {
      await h.send(t);
      await h.settle(t);
      expect(h.sent.length, i + 1);
      expect(find.text('for me'), findsOneWidget);
      expect(h.texts['local/${h.id}'], 'for me');
    }
  });
  testWidgets('timeout keeps draft, retry uses the same sendId, late response is isolated', (t) async {
    final h = _Chat('timeout');
    final answer = Completer<Object?>();
    h.replies.add(answer.future);
    await h.mount(t);
    await h.type(t,'original');
    await h.send(t);
    await t.pump(const Duration(seconds: 60));
    await h.settle(t);
    expect(h.sent, hasLength(1));
    expect(find.text('original'), findsOneWidget);
    await h.send(t);
    expect(h.sent, hasLength(2));
    expect(h.sent.first['sendId'],matches(RegExp(r'^[A-Za-z0-9_-]{16,80}$')));
    expect(h.sent.last['sendId'], h.sent.first['sendId']);
    await h.type(t, 'next');
    answer.complete({'messageId': 'late'});
    await h.settle(t);
    expect(find.text('next'), findsOneWidget);
  });
  testWidgets('workspace switch while waiting cannot clear the old draft', (t) async {
    final h = _Chat('pending');
    final answer = Completer<Object?>();
    h.replies.add(answer.future);
    await h.mount(t);
    await h.type(t,'retained');
    await h.send(t);
    h.workspace = 'other';
    answer.complete({'messageId':'sent'});
    await h.settle(t);
    expect(find.text('retained'), findsOneWidget);
    expect(h.texts['local/${h.id}'], 'retained');
  });
  for (final mode in ['queue', 'steer']) {
    testWidgets('busy direct $mode sends once, keeps subsequent input', (t) async {
      final h = _Chat(mode, busy: true);
      final answer = Completer<Object?>();
      h.replies.add(answer.future);
      await h.mount(t);
      await h.type(t,'current');
      await h.menu(t);
      await t.tap(find.text(mode == 'queue' ? 'Queue after this run' : 'Steer current run'));
      await h.settle(t);
      await h.send(t);
      await h.type(t,'new line');
      expect(h.sent.single['followUp'], mode);
      expect(h.sent.single['sendWorkspace'], 'local');
      expect(h.sent.single['sendId'],isNotEmpty);
      answer.complete(mode == 'queue'
          ? {'ok': true, 'threadId':h.id,'queued':true,'queueId':'q'}
          : {'ok': true, 'threadId':h.id,'steered':true,'message':{'id':'m'}});
      await h.settle(t);
      expect(find.text('new line'), findsOneWidget);
      expect(h.texts['local/${h.id}'], 'new line');
      expect(find.byTooltip('Stop'), findsOneWidget);
      expect(find.byTooltip('Send'), findsNothing);
    });
  }
  testWidgets('room offers automatic queue, never offers forced steering', (t) async {
    final h = _Chat('room', busy:true, room:true);
    await h.mount(t);
    await h.type(t,'room note');
    await h.menu(t);
    expect(find.text('Steer current run'), findsNothing);
    await t.tap(find.text('Queue after this run'));
    await h.settle(t);
    h.replies.add({'ok':true, 'threadId':h.id,'queued':true,'queueId':'q'});
    await h.send(t);
    expect(h.sent.single['followUp'],isNull);
    expect(h.sent.single['groupId'],'room');
    expect(find.text('room note'),findsNothing);
  });
  for (final outcome in ['accepted', 'queued', 'refused', 'timeout', 'wrong-id', 'idle']) {
    testWidgets('room queue-head steer: $outcome never creates another message', (t) async {
      final h = _Chat('room-$outcome', busy: true, room: true);
      final late = Completer<Object?>();
      h.replies.add(outcome == 'idle'
          ? {'ok':true,'threadId':h.id,'message':{'id':'now'}}
          : {'ok':true,'threadId':h.id,'queued':true,'queueId':'first'});
      h.steerReply = switch (outcome) {
        'accepted' => {'ok': true,'threadId':h.id,'steered':true,'queueIds':['first']},
        'queued' => {'ok': true,'threadId':h.id,'queued':true},
        'refused' => {'ok':false,'threadId':h.id},
        'timeout' => late.future,
        _ => {'ok':true,'threadId':h.id,'steered':true,'queueIds':['other']},
      };
      await h.mount(t);
      await h.type(t, 'specific line');
      await h.menu(t);
      await t.tap(find.text('Try to steer the queue head'));
      await h.settle(t);
      await h.send(t);
      expect(h.sent.single['groupId'], 'room');
      expect(h.sent.single.containsKey('followUp'), isFalse);
      if (outcome == 'timeout') {
        await h.type(t, 'next line');
        await t.pump(const Duration(seconds:20));
        late.complete({'ok':true,'threadId':h.id,'steered':true,'queueIds':['first']});
      }
      await h.settle(t);
      expect(h.sent, hasLength(1));
      if (outcome == 'idle') {
        expect(h.steers, isEmpty);
        expect(find.text('Received as a new message.'), findsOneWidget);
      } else {
        expect(h.steers.single, {
          'sendWorkspace':'local','groupId':'room','threadId':h.id,'queueId':'first'
        });
        expect(find.text(switch(outcome) {
          'accepted' => 'Follow-up recorded for this run.',
          'queued' || 'refused' => 'Steering unavailable. The message was queued.',
          _ => 'Message accepted. Check the conversation for steering status.'
        }), findsOneWidget);
      }
      expect(find.text('specific line'), findsNothing);
      if (outcome=='timeout') expect(find.text('next line'), findsOneWidget);
    });
  }
  testWidgets('old prompt callback cannot send after a thread switch', (t) async {
    final h = _Chat('stale');
    await h.mount(t);
    final action = t.widget<ChatEmptyWelcome>(find.byType(ChatEmptyWelcome)).onSelectPrompt;
    await h.switchToB(t);
    action('late');
    await h.settle(t);
    expect(h.sent,isEmpty);
  });
  testWidgets('a nonmatching snapshot owner never receives a card action', (t) async {
    final h = _Chat('identity')..foreign='intruder';
    await h.mount(t);
    await h.type(t,'text');
    await h.send(t);
    await h.settle(t);
    expect(h.sent,isEmpty);
    expect(find.text('text'), findsOneWidget);
  });
}

