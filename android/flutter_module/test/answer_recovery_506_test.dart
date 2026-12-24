import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/core/moze_bridge.dart';
import 'package:openmausbot_flutter/main.dart';
import 'package:openmausbot_flutter/widgets/answer_recovery.dart';
import 'package:openmausbot_flutter/widgets/phone_delivery_queue.dart';

const _chatEvents = EventChannel('com.openmausbot.android/frontend/chat-events');
const _sendId = 'send_1234567890123456';

Future<void> _emit(WidgetTester t, Map<String, Object?> frame) async {
  final data = const StandardMethodCodec().encodeSuccessEnvelope(frame);
  await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .handlePlatformMessage(_chatEvents.name, data, (_) {});
  await t.pump();
  await t.pump(const Duration(milliseconds: 400));
  await t.pump();
}

Future<void> _settle(WidgetTester t) async {
  await t.pump();
  await t.pump(const Duration(milliseconds: 500));
  await t.pump();
  await t.pump(const Duration(milliseconds: 400));
  await t.pump();
}

Map<String, Object?> _payload({
  required String state,
  String threadId = 'a',
  String? runId = 't1',
  String? requestMessageId = 'u1',
  String? replyMessageId,
  String? replyText,
  String partialText = '',
  bool canContinue = false,
  bool safeContinue = true,
  bool idempotentContinue = true,
  String reason = '',
  List<Map<String, Object?>> snapshotMessages = const [],
  List<String> appliedEventIds = const [],
  List<Map<String, Object?>> toolCards = const [],
  String? extraError,
}) =>
    {
      'verified': true,
      'threadId': threadId,
      'state': state,
      'reason': reason,
      if (extraError != null) 'code': extraError,
      'runId': runId,
      'requestMessageId': requestMessageId,
      'replyMessageId': replyMessageId,
      'replyText': replyText,
      'partialText': partialText,
      'canContinue': canContinue,
      'capabilities': {
        'version': 1,
        'answerStatus': true,
        'snapshot': true,
        'safeContinue': safeContinue,
        'idempotentContinue': idempotentContinue,
      },
      'live': {
        'busy': state == 'generating',
        'turnId': runId,
        'requestMessageId': requestMessageId,
        'partialText': partialText,
        'appliedEventIds': appliedEventIds,
        'toolCards': toolCards,
      },
      'snapshot': {
        'messages': snapshotMessages,
        'hasMore': false,
        'activeLeafId': snapshotMessages.isEmpty ? null : snapshotMessages.last['id'],
      },
    };

Map<String, Object?> _userMessage({
  String id = 'u1',
  String text = 'question',
  String sendId = _sendId,
}) =>
    {'id': id, 'role': 'user', 'kind': 'text', 'text': text, 'sendId': sendId, 'at': 1};

Map<String, Object?> _botReply({
  String id = 'r1',
  String text = 'final answer',
  String turnId = 't1',
  String requestMessageId = 'u1',
}) =>
    {
      'id': id,
      'role': 'bot',
      'kind': 'text',
      'text': text,
      'turnId': turnId,
      'requestMessageId': requestMessageId,
      'turnTerminal': true,
      'turnSucceeded': true,
      'at': 2,
    };

class _Harness {
  _Harness({List<Map<String, Object?>>? messages}) : messages = messages ?? [];
  String workspace = 'local';
  String thread = 'a';
  List<Map<String, Object?>> messages;
  bool busy = false;
  final drafts = <String, String>{};
  final widgetState = <String, Object?>{};
  final sent = <Map<String, Object?>>[];
  final verified = <Map<String, Object?>>[];
  final recoverCalls = <Map<String, Object?>>[];
  final continueCalls = <Map<String, Object?>>[];
  FutureOr<Object?> Function(Map<String, Object?> args, int call)? onRecover;
  FutureOr<Object?> Function(Map<String, Object?> args, int call)? onContinue;
  bool recoverMissingPlugin = false;

  String _draftKey(Map<String, Object?> args) =>
      '${args['draftWorkspace']}/${args['botId'] ?? ''}/${args['groupId'] ?? ''}/${args['threadId'] ?? ''}';

  Future<Object?> onCall(MethodCall call) async {
    final args = call.arguments is Map
        ? Map<String, Object?>.from(call.arguments as Map)
        : <String, Object?>{};
    switch (call.method) {
      case 'getActiveWorkspace':
        return workspace == 'local'
            ? {'mode': 'local', 'workspaceEpoch': 1}
            : {
                'mode': 'mac',
                'id': workspace.substring(4),
                'label': 'Mac One',
                'workspaceEpoch': 1,
              };
      case 'getChatSnapshot':
        return {
          'ownerName': 'Scout',
          'botId': args['botId'] ?? 'bot',
          'groupId': args['groupId'] ?? '',
          'threadId': args['threadId'] ?? thread,
          'threads': [
            {'threadId': thread, 'title': 'Alpha'},
          ],
          'messages': messages,
          'busy': busy,
          'hasMore': false,
        };
      case 'getChatDraft':
        return drafts[_draftKey(args)] ?? '';
      case 'saveChatDraft':
        drafts[_draftKey(args)] = '${args['text'] ?? ''}';
        return null;
      case 'getChatAttachmentsDraft':
        return const [];
      case 'saveChatAttachmentsDraft':
        return null;
      case 'getWidgetState':
        final raw = widgetState[args['key']];
        return raw == null
            ? <String, Object?>{}
            : jsonDecode(jsonEncode(raw)) as Map<String, Object?>;
      case 'saveWidgetState':
        widgetState[args['key'] as String] =
            jsonDecode(jsonEncode(args['state']));
        return args['state'];
      case 'recoverChatAnswer':
        recoverCalls.add(args);
        if (recoverMissingPlugin) throw MissingPluginException();
        if (onRecover != null) return onRecover!(args, recoverCalls.length - 1);
        return {'ok': false, 'unsupported': true, 'code': 'answer_recovery_unavailable'};
      case 'continueChatAnswer':
        continueCalls.add(args);
        if (onContinue != null) return onContinue!(args, continueCalls.length - 1);
        return {'ok': false, 'code': 'answer_unavailable'};
      case 'sendChatMessage':
        sent.add(args);
        return {
          'ok': true,
          'threadId': args['threadId'],
          'message': {'id': 'sent-${sent.length}'},
        };
      case 'verifyChatSend':
        verified.add(args);
        return {'ok': true, 'state': 'absent'};
      case 'loadChatMessages':
        return {'messages': <Object?>[], 'hasMore': false};
      case 'stopChat':
        return null;
    }
    return null;
  }

  Future<void> mount(
    WidgetTester t, {
    double textScale = 1,
    Locale locale = const Locale('en'),
    bool reducedMotion = false,
  }) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(500, 980);
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(mozeFrontendChannel, onCall);
    addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(mozeFrontendChannel, null));
    await t.pumpWidget(MaterialApp(
      locale: locale,
      supportedLocales: const [Locale('en'), Locale('zh')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: TextScaler.linear(textScale),
          disableAnimations: reducedMotion,
        ),
        child: child!,
      ),
      home: FlutterChatPage(botId: 'bot', threadId: thread),
    ));
    await _settle(t);
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = binding.defaultBinaryMessenger;

  setUp(() {
    resetMozeDeliveryStateForTesting();
    messenger.setMockStreamHandler(
      _chatEvents,
      MockStreamHandler.inline(
        onListen: (_, __) {},
        onCancel: (_) {},
      ),
    );
  });
  tearDown(() {
    messenger.setMockStreamHandler(_chatEvents, null);
  });

  group('AnswerStreamMerger (item 21)', () {
    AnswerRecoveryResult resultFor(Map<String, Object?> payload) {
      final map = Map<String, Object?>.from(payload);
      final snap = map['snapshot'] as Map;
      final rows = (snap['messages'] as List)
          .map((row) => Map<String, Object?>.from(row as Map))
          .toList();
      return AnswerRecoveryResult(
        supported: true,
        status: AnswerRecoveryStatus.fromMap(map),
        messages: rows,
        hasSnapshot: true,
        capabilities: AnswerRecoveryCapabilities.fromMap(map['capabilities']),
      );
    }

    test('merges duplicate and out-of-order chunks by sequence, tool cards and long code blocks', () {
      final merger = AnswerStreamMerger('a', sendId: _sendId, messageId: 'u1');
      merger.applyResult(resultFor(_payload(
        state: 'generating',
        partialText: 'Start ',
        appliedEventIds: ['ev-snapshot'],
        snapshotMessages: [_userMessage()],
      )));
      // Snapshot-applied delta replay is ignored.
      expect(
        merger.consumeEvent(const AnswerRecoveryEvent(
          eventId: 'ev-snapshot',
          type: 'content.delta',
          threadId: 'a',
          turnId: 't1',
          streamKind: 'assistant_text',
          delta: 'Start ',
          seq: 1,
        )),
        isFalse,
      );
      // Out-of-order chunks: seq 3 arrives before seq 1 and seq 2.
      merger.consumeEvent(const AnswerRecoveryEvent(
        eventId: 'ev-3', type: 'content.delta', threadId: 'a', turnId: 't1',
        streamKind: 'assistant_text', delta: '!', seq: 3,
      ));
      merger.consumeEvent(const AnswerRecoveryEvent(
        eventId: 'ev-1', type: 'content.delta', threadId: 'a', turnId: 't1',
        streamKind: 'assistant_text', delta: 'middle ', seq: 1,
      ));
      merger.consumeEvent(const AnswerRecoveryEvent(
        eventId: 'ev-2', type: 'content.delta', threadId: 'a', turnId: 't1',
        streamKind: 'assistant_text', delta: 'part', seq: 2,
      ));
      // Duplicate seq under a different eventId and duplicate eventId.
      merger.consumeEvent(const AnswerRecoveryEvent(
        eventId: 'ev-2-dup', type: 'content.delta', threadId: 'a', turnId: 't1',
        streamKind: 'assistant_text', delta: 'part', seq: 2,
      ));
      merger.consumeEvent(const AnswerRecoveryEvent(
        eventId: 'ev-3', type: 'content.delta', threadId: 'a', turnId: 't1',
        streamKind: 'assistant_text', delta: '!', seq: 3,
      ));
      expect(merger.streamingText, 'Start middle part!');
      expect(merger.preservedText, 'Start middle part!');

      merger.consumeEvent(const AnswerRecoveryEvent(
        eventId: 'tool-start', type: 'item.started', threadId: 'a', turnId: 't1',
        itemType: 'tool', itemId: 'i1', toolTitle: 'read_file',
      ));
      merger.consumeEvent(const AnswerRecoveryEvent(
        eventId: 'tool-done', type: 'item.completed', threadId: 'a', turnId: 't1',
        itemType: 'tool', itemId: 'i1', ok: false,
      ));
      expect(merger.toolCards.single.name, 'read_file');
      expect(merger.toolCards.single.status, 'failed');

      final longCode = '```dart\n${'final value = 42;\n' * 2500}```';
      expect(longCode.length, greaterThan(40000));
      merger.consumeEvent(AnswerRecoveryEvent(
        eventId: 'full-item', type: 'item.completed', threadId: 'a', turnId: 't1',
        itemType: 'assistant_text', text: longCode,
      ));
      expect(merger.streamingText, longCode);
      merger.consumeEvent(const AnswerRecoveryEvent(
        eventId: 'turn-error', type: 'runtime.error', threadId: 'a', turnId: 't1',
      ));
      expect(merger.state, AnswerRunState.interrupted);
      expect(merger.preservedText, longCode);
      expect(merger.preservedText.length, greaterThan(40000));
    });

    test('completed snapshot fills the final reply once and drops partial text', () {
      final merger = AnswerStreamMerger('a', sendId: _sendId, messageId: 'u1');
      merger.applyResult(resultFor(_payload(
        state: 'generating',
        partialText: 'Hello ',
        appliedEventIds: ['ev-a'],
        snapshotMessages: [_userMessage()],
      )));
      merger.consumeEvent(const AnswerRecoveryEvent(
        eventId: 'ev-b', type: 'content.delta', threadId: 'a', turnId: 't1',
        streamKind: 'assistant_text', delta: 'world', seq: 2,
      ));
      expect(merger.streamingText, 'Hello world');
      final finalReply = _botReply(id: 'r1', text: 'Hello world');
      merger.applyResult(resultFor(_payload(
        state: 'completed',
        replyMessageId: 'r1',
        replyText: 'Hello world',
        snapshotMessages: [_userMessage(), finalReply],
      )));
      expect(merger.state, AnswerRunState.completed);
      expect(merger.finalReplyText, 'Hello world');
      expect(merger.finalReplyMessageId, 'r1');
      expect(merger.preservedText, isEmpty);
      expect(merger.streamingText, isEmpty);
      final replies = merger.messages.where((m) => m['role'] == 'bot' && m['id'] == 'r1').toList();
      expect(replies, hasLength(1));
      expect(replies.single['text'], 'Hello world');
      // Applying the same authoritative snapshot again does not duplicate the row.
      merger.applyResult(resultFor(_payload(
        state: 'completed',
        replyMessageId: 'r1',
        replyText: 'Hello world',
        snapshotMessages: [_userMessage(), finalReply],
      )));
      expect(merger.messages.where((m) => m['id'] == 'r1'), hasLength(1));
    });

    test('app restart starts from the authoritative snapshot without duplicating replayed chunks', () {
      final before = AnswerStreamMerger('a', sendId: _sendId, messageId: 'u1');
      before.applyResult(resultFor(_payload(state: 'generating', partialText: 'one ', snapshotMessages: [_userMessage()])));
      before.consumeEvent(const AnswerRecoveryEvent(
        eventId: 'e1', type: 'content.delta', threadId: 'a', turnId: 't1',
        streamKind: 'assistant_text', delta: 'two', seq: 2,
      ));
      expect(before.streamingText, 'one two');

      // Fresh process: a new merger reads the server snapshot carrying e1/e2.
      final after = AnswerStreamMerger('a', sendId: _sendId, messageId: 'u1');
      after.applyResult(resultFor(_payload(
        state: 'generating',
        partialText: 'one two ',
        appliedEventIds: ['e1', 'e2'],
        snapshotMessages: [_userMessage()],
      )));
      expect(after.consumeEvent(const AnswerRecoveryEvent(
        eventId: 'e1', type: 'content.delta', threadId: 'a', turnId: 't1',
        streamKind: 'assistant_text', delta: 'two', seq: 2,
      )), isFalse);
      expect(after.consumeEvent(const AnswerRecoveryEvent(
        eventId: 'e2', type: 'content.delta', threadId: 'a', turnId: 't1',
        streamKind: 'assistant_text', delta: ' ', seq: 3,
      )), isFalse);
      after.consumeEvent(const AnswerRecoveryEvent(
        eventId: 'e3', type: 'content.delta', threadId: 'a', turnId: 't1',
        streamKind: 'assistant_text', delta: 'three', seq: 4,
      ));
      expect(after.streamingText, 'one two three');
    });

    test('keeps snapshot tool card messages and separates stopped answers from continue', () {
      final toolRow = <String, Object?>{
        'id': 'tool-1',
        'role': 'bot',
        'kind': 'activity',
        'tool': {'name': 'run_command', 'ok': true},
        'turnId': 't1',
        'requestMessageId': 'u1',
      };
      final merger = AnswerStreamMerger('a', sendId: _sendId, messageId: 'u1');
      merger.applyResult(resultFor(_payload(
        state: 'stopped',
        partialText: 'kept',
        replyMessageId: null,
        snapshotMessages: [_userMessage(), toolRow],
      )));
      expect(merger.state, AnswerRunState.stopped);
      expect(merger.preservedText, 'kept');
      expect(merger.messages.any((m) => m['id'] == 'tool-1'), isTrue);
      final stopped = AnswerRecoveryStatus.fromMap(_payload(
        state: 'stopped', canContinue: false, partialText: 'kept',
      ));
      expect(stopped.canOfferContinue, isFalse);
      final interrupted = AnswerRecoveryStatus.fromMap(_payload(
        state: 'interrupted', canContinue: true,
      ));
      expect(interrupted.canOfferContinue, isTrue);
      final noIdempotency = AnswerRecoveryStatus.fromMap(_payload(
        state: 'interrupted', canContinue: true, idempotentContinue: false,
      ));
      expect(noIdempotency.canOfferContinue, isFalse);
      expect(noIdempotency.capabilities.canOfferContinue, isFalse);
    });
  });

  group('AnswerRecoveryApi protocol parsing', () {
    test('treats missing plugin / unsupported maps as old server and parses continue states', () async {
      late Map<String, Object?> reply;
      var throwMissing = true;
      Future<Object?> handler(MethodCall call) async {
        if (throwMissing) throw MissingPluginException();
        return reply;
      }
      messenger.setMockMethodCallHandler(mozeFrontendChannel, handler);
      addTearDown(() => messenger.setMockMethodCallHandler(mozeFrontendChannel, null));

      final missing = await AnswerRecoveryApi.recover(
        workspace: 'local', botId: 'bot', groupId: '', threadId: 'a',
      );
      expect(missing.supported, isFalse);
      expect(missing.explicitlyUnsupported, isTrue);

      throwMissing = false;
      reply = {'ok': false, 'unsupported': true, 'code': 'answer_recovery_unavailable'};
      final unsupported = await AnswerRecoveryApi.recover(
        workspace: 'local', botId: 'bot', groupId: '', threadId: 'a',
      );
      expect(unsupported.supported, isFalse);
      expect(unsupported.explicitlyUnsupported, isTrue);

      reply = _payload(state: 'interrupted', partialText: 'kept', canContinue: true);
      final interrupted = await AnswerRecoveryApi.recover(
        workspace: 'local', botId: 'bot', groupId: '', threadId: 'a', sendId: _sendId,
      );
      expect(interrupted.supported, isTrue);
      expect(interrupted.status?.state, AnswerRunState.interrupted);
      expect(interrupted.status?.canOfferContinue, isTrue);

      reply = {'verified': true, 'threadId': 'other', 'state': 'completed', 'capabilities': {}};
      final foreign = await AnswerRecoveryApi.recover(
        workspace: 'local', botId: 'bot', groupId: '', threadId: 'a',
      );
      expect(foreign.supported, isFalse);
      expect(foreign.errorCode, 'thread_mismatch');

      reply = {
        'ok': true, 'kind': 'new_turn', 'turnId': 't2', 'continuedFromTurnId': 't1',
        'requestMessageId': 'u1', 'replayed': false, 'newRequest': true, 'mayHaveCost': true, 'idempotent': true,
      };
      final started = await AnswerRecoveryApi.continueAnswer(
        workspace: 'local', botId: 'bot', groupId: '', threadId: 'a',
        continueId: 'cont_aaaaaaaaaaaaaaaaaaaaaaaa', sendId: _sendId,
      );
      expect(started.accepted, isTrue);
      expect(started.turnId, 't2');
      expect(started.newRequest, isTrue);
      expect(started.mayHaveCost, isTrue);

      reply = {'ok': false, 'code': 'already_continued', 'turnId': 't2', 'kind': 'new_turn'};
      final already = await AnswerRecoveryApi.continueAnswer(
        workspace: 'local', botId: 'bot', groupId: '', threadId: 'a',
        continueId: 'cont_bbbbbbbbbbbbbbbbbbbbbbbb', sendId: _sendId,
      );
      expect(already.alreadyContinued, isTrue);
      expect(already.needsResync, isTrue);
      expect(already.turnId, 't2');

      reply = {'ok': false, 'code': 'continue_unconfirmed', 'fallback': 'read_only'};
      final unconfirmed = await AnswerRecoveryApi.continueAnswer(
        workspace: 'local', botId: 'bot', groupId: '', threadId: 'a',
        continueId: 'cont_cccccccccccccccccccccccc', sendId: _sendId,
      );
      expect(unconfirmed.unconfirmed, isTrue);
      expect(unconfirmed.needsResync, isTrue);

      reply = {'ok': false, 'code': 'continue_unsupported', 'fallback': 'read_only'};
      final noContinue = await AnswerRecoveryApi.continueAnswer(
        workspace: 'local', botId: 'bot', groupId: '', threadId: 'a',
        continueId: 'cont_dddddddddddddddddddddddd', sendId: _sendId,
      );
      expect(noContinue.unsupported, isTrue);
      expect(noContinue.needsResync, isFalse);
    });

    test('times out as unconfirmed and never claims a new request succeeded', () async {
      final pending = Completer<Object?>();
      messenger.setMockMethodCallHandler(mozeFrontendChannel, (call) => pending.future);
      addTearDown(() => messenger.setMockMethodCallHandler(mozeFrontendChannel, null));
      final result = await AnswerRecoveryApi.continueAnswer(
        workspace: 'local', botId: 'bot', groupId: '', threadId: 'a',
        continueId: 'cont_eeeeeeeeeeeeeeeeeeeeeeee', sendId: _sendId,
        timeout: const Duration(milliseconds: 5),
      );
      expect(result.unconfirmed, isTrue);
      expect(result.code, 'timeout');
      expect(result.accepted, isFalse);
      expect(result.needsResync, isTrue);
    });
  });

  group('Chat answer recovery flows (items 20-23)', () {
    testWidgets('reconnect recovery fills a completed reply, follows a running answer and discards stale workspace results', (t) async {
      // 1. Reconnect after a disconnect: authoritative snapshot fills the final reply, zero sends.
      final first = _Harness(messages: [_userMessage(), _botReply()]);
      await first.mount(t);
      expect(first.recoverCalls, isEmpty);
      expect(first.sent, isEmpty);
      first.onRecover = (args, _) => _payload(
        state: 'completed',
        replyMessageId: 'r2',
        replyText: 'Recovered final answer',
        snapshotMessages: [_userMessage(), _botReply(id: 'r2', text: 'Recovered final answer')],
      );
      await _emit(t, {'kind': 'connection', 'connected': true});
      await _settle(t);
      expect(first.recoverCalls, hasLength(1));
      expect(first.recoverCalls.single['sendId'], _sendId);
      expect(first.recoverCalls.single['sendWorkspace'], 'local');
      expect(find.textContaining('Recovered final answer', findRichText: true), findsWidgets);
      expect(find.byKey(const ValueKey('answer-recovery-card')), findsNothing);
      expect(first.sent, isEmpty);
      expect(first.continueCalls, isEmpty);

      // 2. Still running: resubscribe, merge out-of-order and duplicate chunks, then fill the final reply.
      await t.pumpWidget(const SizedBox.shrink());
      await t.pump();
      resetMozeDeliveryStateForTesting();
      final h = _Harness(messages: [_userMessage()])..busy = true;
      h.onRecover = (args, call) => _payload(
        state: 'generating',
        partialText: 'Hello',
        appliedEventIds: ['ev-a'],
        snapshotMessages: [_userMessage()],
      );
      await h.mount(t);
      expect(h.recoverCalls, hasLength(1));
      expect(h.sent, isEmpty);
      expect(find.textContaining('Hello', findRichText: true), findsWidgets);
      expect(find.byTooltip('Stop'), findsOneWidget);

      await _emit(t, {
        'kind': 'runtime', 'seq': 3,
        'event': {
          'eventId': 'ev-3', 'type': 'content.delta', 'threadId': 'a', 'turnId': 't1',
          'streamKind': 'assistant_text', 'delta': '!',
        },
      });
      await _emit(t, {
        'kind': 'runtime', 'seq': 2,
        'event': {
          'eventId': 'ev-2', 'type': 'content.delta', 'threadId': 'a', 'turnId': 't1',
          'streamKind': 'assistant_text', 'delta': ' world',
        },
      });
      await _emit(t, {
        'kind': 'runtime', 'seq': 3,
        'event': {
          'eventId': 'ev-3-dup', 'type': 'content.delta', 'threadId': 'a', 'turnId': 't1',
          'streamKind': 'assistant_text', 'delta': '!',
        },
      });
      expect(find.textContaining('Hello world!', findRichText: true), findsWidgets);
      expect(h.sent, isEmpty);

      h.busy = false;
      h.messages = [_userMessage(), _botReply(id: 'r1', text: 'Hello world!')];
      h.onRecover = (args, _) => _payload(
        state: 'completed',
        replyMessageId: 'r1',
        replyText: 'Hello world!',
        snapshotMessages: h.messages,
      );
      await _emit(t, {
        'kind': 'runtime', 'seq': 4,
        'event': {
          'eventId': 'ev-done', 'type': 'turn.completed', 'threadId': 'a', 'turnId': 't1', 'ok': true,
        },
      });
      await _settle(t);
      expect(find.textContaining('Hello world!', findRichText: true), findsWidgets);
      expect(find.byKey(const ValueKey('answer-recovery-card')), findsNothing);
      expect(h.sent, isEmpty);

      // 3. Workspace switches while an old answer request is in flight: its result is discarded.
      await t.pumpWidget(const SizedBox.shrink());
      await t.pump();
      resetMozeDeliveryStateForTesting();
      final late = _Harness(messages: [_userMessage(), _botReply()]);
      await late.mount(t);
      final pending = Completer<Object?>();
      late.onRecover = (args, _) => pending.future;
      await _emit(t, {'kind': 'connection', 'connected': true});
      expect(late.recoverCalls, hasLength(1));
      late.workspace = 'mac:other';
      pending.complete(_payload(
        state: 'completed',
        replyMessageId: 'r-old',
        replyText: 'STALE OLD WORKSPACE ANSWER',
        snapshotMessages: [_userMessage(), _botReply(id: 'r-old', text: 'STALE OLD WORKSPACE ANSWER')],
      ));
      await _settle(t);
      expect(find.textContaining('STALE OLD WORKSPACE ANSWER', findRichText: true), findsNothing);
      expect(find.byKey(const ValueKey('answer-recovery-card')), findsNothing);
      expect(late.sent, isEmpty);
    });

    testWidgets('interrupted answer keeps partial text, offers three choices and requires cost confirmation before continue', (t) async {
      final h = _Harness(messages: [_userMessage()]);
      const partial = 'Half a code block\n```dart\nfinal x = 1;';
      h.onRecover = (args, call) => _payload(
        state: call == 0 ? 'interrupted' : 'generating',
        partialText: call == 0 ? partial : '',
        canContinue: call == 0,
        reason: 'failed_turn',
        snapshotMessages: [_userMessage()],
      );
      await h.mount(t);
      expect(h.recoverCalls, hasLength(1));
      expect(find.textContaining('Answer interrupted'), findsOneWidget);
      expect(find.textContaining('Half a code block', findRichText: true), findsWidgets);
      expect(find.byKey(const ValueKey('answer-recovery-resync')), findsOneWidget);
      expect(find.byKey(const ValueKey('answer-recovery-continue')), findsOneWidget);
      expect(find.byKey(const ValueKey('answer-recovery-keep')), findsOneWidget);

      // First open the cost dialog and cancel: no request is issued.
      await t.tap(find.byKey(const ValueKey('answer-recovery-continue')));
      await t.pump();
      await t.pump(const Duration(milliseconds: 200));
      expect(find.textContaining('may use model credits', findRichText: true), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('answer-continue-cancel')));
      await t.pump();
      await t.pump(const Duration(milliseconds: 200));
      expect(h.continueCalls, isEmpty);

      // Confirming starts exactly one new-turn request with confirmCost and a client continueId.
      h.busy = true;
      h.onContinue = (args, _) => {
        'ok': true, 'kind': 'new_turn', 'turnId': 't2', 'continuedFromTurnId': 't1',
        'requestMessageId': 'u1', 'replayed': false, 'newRequest': true,
        'idempotent': true, 'mayHaveCost': true, 'threadId': 'a',
      };
      await t.tap(find.byKey(const ValueKey('answer-recovery-continue')));
      await t.pump();
      await t.pump(const Duration(milliseconds: 200));
      await t.tap(find.byKey(const ValueKey('answer-continue-confirm')));
      await _settle(t);
      expect(h.continueCalls, hasLength(1));
      final call = h.continueCalls.single;
      expect(call['confirmCost'], isTrue);
      expect(call['turnId'], 't1');
      expect(call['messageId'], 'u1');
      expect(call['sendWorkspace'], 'local');
      expect('${call['continueId']}', matches(RegExp(r'^cont_[0-9a-f]{32}$')));
      expect(h.sent, isEmpty);
      expect(find.textContaining('Started a new turn', findRichText: true), findsOneWidget);
    });

    testWidgets('a lost continue receipt stays unconfirmed, reuses the same continueId and never promises no charge', (t) async {
      final h = _Harness(messages: [_userMessage()]);
      h.onRecover = (args, _) => _payload(
        state: 'interrupted', partialText: 'partial kept', canContinue: true,
        snapshotMessages: [_userMessage()],
      );
      h.onContinue = (args, _) => {'ok': false, 'code': 'continue_unconfirmed', 'error': 'lost'};
      await h.mount(t);
      Future<void> tapContinueAndConfirm() async {
        await t.tap(find.byKey(const ValueKey('answer-recovery-continue')));
        await t.pump();
        await t.pump(const Duration(milliseconds: 200));
        await t.tap(find.byKey(const ValueKey('answer-continue-confirm')));
        await _settle(t);
      }

      await tapContinueAndConfirm();
      expect(h.continueCalls, hasLength(1));
      expect(find.textContaining('Continue result unknown'), findsOneWidget);
      expect(find.textContaining('no promise about charges'), findsOneWidget);
      // The prompt and partial text remain; no automatic retry happened.
      expect(find.textContaining('partial kept', findRichText: true), findsWidgets);
      expect(find.byKey(const ValueKey('answer-recovery-continue')), findsOneWidget);
      await tapContinueAndConfirm();
      expect(h.continueCalls, hasLength(2));
      expect(h.continueCalls[0]['continueId'], h.continueCalls[1]['continueId']);
      expect(h.sent, isEmpty);
    });

    testWidgets('a stopped answer shows no continue button and never resumes on resync', (t) async {
      final h = _Harness(messages: [_userMessage()]);
      h.onRecover = (args, _) => _payload(
        state: 'stopped', partialText: 'kept partial', canContinue: false,
        reason: 'user_stopped', snapshotMessages: [_userMessage()],
      );
      await h.mount(t);
      expect(find.textContaining('You stopped this answer'), findsOneWidget);
      expect(find.textContaining('kept partial', findRichText: true), findsWidgets);
      expect(find.byKey(const ValueKey('answer-recovery-continue')), findsNothing);
      await t.tap(find.byKey(const ValueKey('answer-recovery-resync')));
      await _settle(t);
      expect(find.byKey(const ValueKey('answer-recovery-continue')), findsNothing);
      expect(h.continueCalls, isEmpty);
      expect(h.sent, isEmpty);
      expect(find.textContaining('kept partial', findRichText: true), findsWidgets);
    });

    testWidgets('old server without the capability only offers re-sync and view conversation', (t) async {
      final h = _Harness(messages: [_userMessage()]);
      h.onRecover = (args, _) => {
        'ok': false, 'unsupported': true, 'code': 'answer_recovery_unavailable',
      };
      await h.mount(t);
      expect(find.textContaining('This server cannot verify the answer'), findsOneWidget);
      expect(find.byKey(const ValueKey('answer-recovery-resync')), findsOneWidget);
      expect(find.byKey(const ValueKey('answer-recovery-view')), findsOneWidget);
      expect(find.byKey(const ValueKey('answer-recovery-continue')), findsNothing);
      expect(find.byKey(const ValueKey('answer-recovery-keep')), findsNothing);
      final before = h.recoverCalls.length;
      await t.tap(find.byKey(const ValueKey('answer-recovery-resync')));
      await _settle(t);
      expect(h.recoverCalls.length, before);
      await t.tap(find.byKey(const ValueKey('answer-recovery-view')));
      await _settle(t);
      expect(find.byKey(const ValueKey('answer-recovery-card')), findsNothing);
      expect(h.continueCalls, isEmpty);
      expect(h.sent, isEmpty);
    });

    testWidgets('keep as is dismisses the prompt but keeps the received text', (t) async {
      final h = _Harness(messages: [_userMessage()]);
      h.onRecover = (args, _) => _payload(
        state: 'interrupted', partialText: 'received words kept', canContinue: true,
        snapshotMessages: [_userMessage()],
      );
      await h.mount(t);
      expect(find.byKey(const ValueKey('answer-recovery-card')), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('answer-recovery-keep')));
      await _settle(t);
      expect(find.byKey(const ValueKey('answer-recovery-card')), findsNothing);
      expect(find.textContaining('received words kept', findRichText: true), findsWidgets);
      expect(h.continueCalls, isEmpty);
      expect(h.sent, isEmpty);
    });

    testWidgets('app restart reads the authoritative snapshot and fills the final reply', (t) async {
      final first = _Harness(messages: [_userMessage()]);
      first.onRecover = (args, _) => _payload(
        state: 'interrupted', partialText: 'saved partial text', canContinue: true,
        snapshotMessages: [_userMessage()],
      );
      await first.mount(t);
      expect(find.textContaining('saved partial text', findRichText: true), findsWidgets);
      expect(find.byKey(const ValueKey('answer-recovery-card')), findsOneWidget);

      await t.pumpWidget(const SizedBox.shrink());
      resetMozeDeliveryStateForTesting();
      final restarted = _Harness(messages: [_userMessage()]);
      restarted.onRecover = (args, _) => _payload(
        state: 'completed',
        replyMessageId: 'r1',
        replyText: 'Final answer after restart',
        snapshotMessages: [_userMessage(), _botReply(id: 'r1', text: 'Final answer after restart')],
      );
      await restarted.mount(t);
      expect(restarted.sent, isEmpty);
      expect(restarted.continueCalls, isEmpty);
      expect(find.textContaining('Final answer after restart', findRichText: true), findsWidgets);
      expect(find.byKey(const ValueKey('answer-recovery-card')), findsNothing);
    });

    testWidgets('recovery prompt survives 200% text, Chinese locale and reduced motion', (t) async {
      final h = _Harness(messages: [_userMessage()]);
      h.onRecover = (args, _) => _payload(
        state: 'interrupted', partialText: '已收到的部分文字', canContinue: true,
        snapshotMessages: [_userMessage()],
      );
      await h.mount(t, textScale: 2.0, locale: const Locale('zh'), reducedMotion: true);
      expect(t.takeException(), isNull);
      expect(find.textContaining('回答已中断'), findsOneWidget);
      expect(find.textContaining('重新同步'), findsOneWidget);
      expect(find.textContaining('从这里继续'), findsOneWidget);
      expect(find.textContaining('保留现状'), findsOneWidget);
      await t.ensureVisible(find.byKey(const ValueKey('answer-recovery-keep')));
      await t.tap(find.byKey(const ValueKey('answer-recovery-keep')));
      await _settle(t);
      expect(t.takeException(), isNull);
      expect(find.byKey(const ValueKey('answer-recovery-card')), findsNothing);
      expect(find.textContaining('已收到的部分文字', findRichText: true), findsWidgets);
    });

    testWidgets('restart without the old message body keeps pending confirmation and never uses the draft', (t) async {
      final h = _Harness(messages: [
        _userMessage(id: 'u1', text: 'newer question', sendId: 'send_other_1234567890'),
        _botReply(id: 'r1', text: 'answer', requestMessageId: 'u1'),
      ]);
      final oldText = 'old message body';
      final fingerprint = mozeDeliveryFingerprint(
        workspace: 'local', botId: 'bot', groupId: '', threadId: 'a', text: oldText,
      );
      h.drafts['local/bot//a'] = oldText;
      h.widgetState[MozeDeliveryLedger.storageKeyFor('local')] = {
        'v': 1,
        'workspace': 'local',
        'entries': [
          {
            'sendId': 'send_old_1234567890',
            'status': 'awaiting',
            'at': DateTime.now().millisecondsSinceEpoch,
            'fingerprint': fingerprint,
            'reason': 'timeout',
            'botId': 'bot',
            'groupId': '',
            'threadId': 'a',
          },
        ],
      };
      await h.mount(t);
      // Heading of the separate delivery ledger, not an answer card.
      expect(find.textContaining('Pending confirmation'), findsWidgets);
      expect(h.verified, isEmpty, reason: 'send-status must not be called without the original body');
      expect(h.recoverCalls, isEmpty);
      final ledger = MozeDeliveryLedger.forWorkspace('local');
      await ledger.ensureLoaded();
      final entry = ledger.bySendId('send_old_1234567890');
      expect(entry?.status, MozeSendStatus.awaitingConfirmation);
      expect(entry?.reason, 'params_missing');
      expect(find.text('old message body'), findsOneWidget);
    });
  });
}
