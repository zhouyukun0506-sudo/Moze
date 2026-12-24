import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/core/moze_bridge.dart';
import 'package:openmausbot_flutter/main.dart';
import 'package:openmausbot_flutter/widgets/phone_delivery_queue.dart';

class _OutboxNative {
  String storage = 'a' * 64;
  int version = 0;
  final records = <String, ({String rev, String value})>{};
  final storageIds = <String, String>{};

  Future<Object?> handle(MethodCall call) async {
    final args = call.arguments is Map ? call.arguments as Map : const {};
    final scope = Map<String, String>.from((args['scope'] as Map?) ?? const {});
    final name = jsonEncode([scope['deviceId'], scope['grantId'], scope['botId'], scope['threadId']]);
    final id = storageIds.putIfAbsent(name, () => storage);
    if (call.method == 'readRelayOutbox') {
      final record = records[name];
      return {'storageId': id, 'rev': record?.rev ?? '', 'value': record?.value};
    }
    if (call.method == 'writeRelayOutbox') {
      final record = records[name];
      if (args['storageId'] != id ||
          args['expected'] != (record?.rev ?? '') ||
          !args.containsKey('value')) {
        throw PlatformException(code: 'revision_changed');
      }
      final value = args['value'] as String?;
      if (value == null) {
        records.remove(name);
        return '';
      }
      final rev = (++version).toRadixString(16).padLeft(64, '0');
      records[name] = (rev: rev, value: value);
      return rev;
    }
    throw MissingPluginException();
  }
}

class _Harness {
  String workspace = 'local';
  String thread = 'a';
  List<Map<String, Object?>> messages = [];
  bool busy = false;
  final widgetState = <String, Map<String, Object?>>{};
  final drafts = <String, String>{};
  final attachmentDrafts = <String, List<Map<String, Object?>>>{};
  final outbox = _OutboxNative();
  final sent = <Map<String, Object?>>[];
  final verified = <Map<String, Object?>>[];
  final replies = <FutureOr<Object?>>[];
  final verifyReplies = <FutureOr<Object?>>[];
  FutureOr<Object?> Function(Map<String, Object?>, int call)? onSend;
  FutureOr<Object?> Function(Map<String, Object?>, int call)? onVerify;
  FutureOr<Object?> Function(Map<String, Object?>, int call)? onLoadMessages;
  List<Map<String, Object?>>? Function(Map<String, Object?>)? onCheckAttachments;
  List<Map<String, Object?>> picked = const [];
  int loadMessagesCalls = 0;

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
            : {'mode': 'mac', 'id': workspace.substring(4), 'label': 'Mac One', 'workspaceEpoch': 1};
      case 'getChatSnapshot':
        return {
          'ownerName': 'Scout',
          'botId': args['botId'] ?? 'bot',
          'groupId': args['groupId'] ?? '',
          'threadId': args['threadId'] ?? thread,
          'threads': [
            {'threadId': 'a', 'title': 'Alpha'},
            {'threadId': 'b', 'title': 'Beta'},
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
        return attachmentDrafts[_draftKey(args)] ?? const [];
      case 'saveChatAttachmentsDraft':
        attachmentDrafts[_draftKey(args)] =
            List<Map<String, Object?>>.from((args['attachments'] as List? ?? const []).map((e) => Map<String, Object?>.from(e as Map)));
        return null;
      case 'pickChatAttachments':
        return picked;
      case 'checkChatAttachments':
        return onCheckAttachments?.call(args);
      case 'getChatDraftThumbnail':
        return null;
      case 'getWidgetState':
        final raw = widgetState[args['key']];
        return raw == null ? <String, Object?>{} : jsonDecode(jsonEncode(raw)) as Map<String, Object?>;
      case 'saveWidgetState':
        widgetState[args['key'] as String] =
            Map<String, Object?>.from(jsonDecode(jsonEncode(args['state'])) as Map);
        return args['state'];
      case 'readRelayOutbox':
      case 'writeRelayOutbox':
        return outbox.handle(call);
      case 'sendChatMessage':
        sent.add(args);
        if (onSend != null) return onSend!(args, sent.length - 1);
        return replies.isEmpty ? {'ok': true, 'threadId': args['threadId'], 'message': {'id': 'sent'}} : replies.removeAt(0);
      case 'verifyChatSend':
        verified.add(args);
        if (onVerify != null) return onVerify!(args, verified.length - 1);
        return verifyReplies.isEmpty ? {'ok': true, 'state': 'absent'} : verifyReplies.removeAt(0);
      case 'loadChatMessages':
        loadMessagesCalls++;
        if (onLoadMessages != null) return onLoadMessages!(args, loadMessagesCalls - 1);
        return {'messages': <Object?>[], 'hasMore': false};
      default:
        return null;
    }
  }

  Future<void> mount(WidgetTester t, {String? initialMessageId}) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(500, 980);
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(mozeFrontendChannel, onCall);
    addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(mozeFrontendChannel, null));
    await t.pumpWidget(MaterialApp(
      home: FlutterChatPage(
        botId: 'bot',
        threadId: thread,
        initialMessageId: initialMessageId,
      ),
    ));
    await settle(t);
  }

  Future<void> settle(WidgetTester t) async {
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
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

  String composerText(WidgetTester t) =>
      t.widget<TextField>(find.byType(TextField).first).controller!.text;

  List<Map<String, Object?>> outboxItems() {
    for (final record in outbox.records.values) {
      final decoded = jsonDecode(record.value) as Map;
      return (decoded['items'] as List).map((e) => Map<String, Object?>.from(e as Map)).toList();
    }
    return const [];
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  setUp(() {
    resetMozeDeliveryStateForTesting();
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(mozeFrontendChannel, null);
  });

  group('PhoneDeliveryQueue verification and cancel', () {
    late _OutboxNative native;
    setUp(() {
      native = _OutboxNative();
      messenger.setMockMethodCallHandler(mozeFrontendChannel, native.handle);
    });
    PhoneDeliveryQueue queue() => PhoneDeliveryQueue.forThread(
        deviceId: 'mac1', botId: 'bot', threadId: 'a', grantId: 'paired-mac');
    Future<Map<String, Object?>> offline(String kind, Map<String, Object?> body) async =>
        throw const PhoneDeliveryException(retryable: true);
    Future<Map<String, Object?>> accepted(String kind, Map<String, Object?> body) async =>
        {'accepted': true};

    test('flush verifies before resending: confirmed removes without a request, unknown keeps pending', () async {
      final q = queue();
      expect(await q.send('hello', offline), PhoneDeliveryState.pending);
      final id = q.items.single['id'] as String;
      final requests = <String>[];
      final confirmed = <String>[];
      expect(
          await q.flush((kind, body) async {
            requests.add(body['clientId'] as String);
            return {'accepted': true};
          }, verify: (kind, item) async => const PhoneVerificationResult.unknown(), onConfirmed: (id, _) => confirmed.add(id)),
          PhoneDeliveryState.pending);
      expect(requests, isEmpty);
      expect(q.items.single['id'], id);
      expect(
          await q.flush((kind, body) async {
            requests.add(body['clientId'] as String);
            return {'accepted': true};
          }, verify: (kind, item) async => PhoneVerificationResult.confirmed(messageId: 'm1'), onConfirmed: (id, _) => confirmed.add(id)),
          PhoneDeliveryState.delivered);
      expect(requests, isEmpty);
      expect(confirmed, [id]);
      expect(q.isPending, isFalse);
      expect(native.records, isEmpty);
    });

    test('verified absent resends the exact original sendId; conflict blocks', () async {
      final q = queue();
      expect(await q.send('hello', offline), PhoneDeliveryState.pending);
      final id = q.items.single['id'] as String;
      final seen = <String>[];
      expect(
          await q.flush((kind, body) async {
            seen.add(body['clientId'] as String);
            return {'accepted': true};
          }, verify: (kind, item) async => const PhoneVerificationResult.absent()),
          PhoneDeliveryState.delivered);
      expect(seen, [id]);
      expect(await q.send('other', offline), PhoneDeliveryState.pending);
      expect(
          await q.flush(accepted, verify: (kind, item) async => const PhoneVerificationResult.conflict()),
          PhoneDeliveryState.refused);
      expect(q.blocked, isTrue);
    });

    test('cancelPending removes only queued items; receipt race wins', () async {
      final q = queue();
      expect(await q.send('hello', offline), PhoneDeliveryState.pending);
      final id = q.items.single['id'] as String;
      final cancelled = await queue().cancelPending(id);
      expect(cancelled.outcome, PhoneCancelOutcome.cancelled);
      expect(cancelled.text, 'hello');
      expect(native.records, isEmpty);
      expect((await queue().cancelPending(id)).outcome, PhoneCancelOutcome.notFound);

      final blocked = queue();
      expect(await blocked.send('no', (_, __) async => throw const PhoneDeliveryException(retryable: false)), PhoneDeliveryState.refused);
      expect(blocked.blocked, isTrue);
      expect((await blocked.cancelPending(blocked.heldId!)).outcome, PhoneCancelOutcome.notCancellable);
      native.records.clear();

      final racing = queue();
      final gate = Completer<Map<String, Object?>>();
      final sending = racing.send('race', (kind, body) => gate.future);
      // Wait for the single-threaded queue to be inside the request.
      await Future<void>.delayed(const Duration(milliseconds: 10));
      final cancel = racing.cancelPending(racing.items.single['id'] as String);
      gate.complete({'accepted': true});
      expect(await sending, PhoneDeliveryState.delivered);
      expect((await cancel).outcome, PhoneCancelOutcome.notFound);

      final retrying = queue();
      final fail = Completer<Map<String, Object?>>();
      final sending2 = retrying.send('retry', (kind, body) => fail.future);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      final cancel2 = retrying.cancelPending(retrying.items.single['id'] as String);
      fail.completeError(const PhoneDeliveryException(retryable: true));
      expect(await sending2, PhoneDeliveryState.pending);
      final result = await cancel2;
      expect(result.outcome, PhoneCancelOutcome.cancelled);
      expect(result.text, 'retry');
    });

    test('resolveConfirmed removes a transcript-confirmed item without sending', () async {
      final q = queue();
      expect(await q.send('hello', offline), PhoneDeliveryState.pending);
      final id = q.items.single['id'] as String;
      expect(await queue().resolveConfirmed(id), isTrue);
      final reopened = queue();
      await reopened.restore();
      expect(reopened.isPending, isFalse);
      expect(native.records, isEmpty);
    });
  });

  group('per-message delivery status', () {
    testWidgets('only a real receipt shows Delivered; assistant reply status stays separate', (t) async {
      final h = _Harness();
      final answer = Completer<Object?>();
      h.replies.add(answer.future);
      await h.mount(t);
      await h.type(t, 'hello');
      await h.send(t);
      await h.settle(t);
      expect(find.text('Delivered'), findsNothing);
      expect(find.bySemanticsLabel('Preparing a reply'), findsOneWidget);
      final sendId = h.sent.single['sendId'] as String;
      h.messages = [
        {'id': 'm1', 'role': 'user', 'kind': 'text', 'text': 'hello', 'sendId': sendId},
      ];
      answer.complete({'ok': true, 'threadId': 'a', 'message': {'id': 'm1', 'sendId': sendId}});
      await h.settle(t);
      expect(find.text('Delivered'), findsOneWidget);
      expect(find.byKey(const ValueKey('message-delivery-m1')), findsOneWidget);
    });

    testWidgets('explicit refusal shows Not delivered and cancel explains the boundary', (t) async {
      final h = _Harness();
      h.onSend = (args, _) => {'ok': false};
      await h.mount(t);
      await h.type(t, 'refused text');
      await h.send(t);
      await h.settle(t);
      expect(find.text('Not delivered'), findsOneWidget);
      expect(h.composerText(t), 'refused text');
      await t.tap(find.text('Cancel'));
      await h.settle(t);
      expect(find.textContaining('already left this phone or its state is unknown'), findsOneWidget);
      expect(h.composerText(t), 'refused text');
    });

    testWidgets('timeout shows Pending confirmation; verify-before-retry never resends confirmed content', (t) async {
      final h = _Harness();
      final stuck = Completer<Object?>();
      h.replies.add(stuck.future);
      await h.mount(t);
      await h.type(t, 'original');
      await h.send(t);
      await t.pump(const Duration(seconds: 36));
      await h.settle(t);
      expect(h.sent, hasLength(1));
      expect(find.text('Pending confirmation'), findsOneWidget);
      expect(h.composerText(t), 'original');
      final sendId = h.sent.single['sendId'] as String;
      h.onVerify = (args, _) {
        h.messages = [
          {'id': 'm-confirmed', 'role': 'user', 'kind': 'text', 'text': 'original', 'sendId': sendId},
        ];
        return {'ok': true, 'state': 'confirmed', 'messageId': 'm-confirmed'};
      };
      await h.send(t);
      await h.settle(t);
      expect(h.sent, hasLength(1));
      expect(h.verified, hasLength(1));
      expect(h.verified.single['sendId'], sendId);
      expect(find.text('Delivered'), findsOneWidget);
      expect(h.composerText(t), isEmpty);
    });

    testWidgets('old endpoint that cannot verify keeps pending confirmation and never resends', (t) async {
      final h = _Harness();
      final stuck = Completer<Object?>();
      h.replies.add(stuck.future);
      await h.mount(t);
      await h.type(t, 'old endpoint');
      await h.send(t);
      await t.pump(const Duration(seconds: 36));
      await h.settle(t);
      h.onVerify = (args, _) => throw MissingPluginException();
      await h.send(t);
      await h.settle(t);
      expect(h.sent, hasLength(1));
      expect(h.verified, hasLength(1));
      expect(find.text('Pending confirmation'), findsOneWidget);
      expect(find.textContaining('Check the conversation before retrying'), findsOneWidget);
      expect(h.composerText(t), 'old endpoint');
    });

    testWidgets('restart after lost receipt confirms from the transcript without resending or re-arming the draft', (t) async {
      final h = _Harness();
      final stuck = Completer<Object?>();
      h.replies.add(stuck.future);
      await h.mount(t);
      await h.type(t, 'persisted');
      await h.send(t);
      await t.pump(const Duration(seconds: 36));
      await h.settle(t);
      final sendId = h.sent.single['sendId'] as String;
      expect(h.drafts['local/bot//a'], 'persisted');
      // Simulate process restart with the same persisted ledger + transcript.
      await t.pumpWidget(const SizedBox.shrink());
      resetMozeDeliveryStateForTesting();
      h.messages = [
        {'id': 'm-restart', 'role': 'user', 'kind': 'text', 'text': 'persisted', 'sendId': sendId},
      ];
      await h.mount(t);
      await h.settle(t);
      expect(h.sent, hasLength(1));
      expect(h.verified, isEmpty);
      expect(find.text('Delivered'), findsOneWidget);
      expect(h.composerText(t), isEmpty);
      expect(h.drafts['local/bot//a'], isEmpty);
    });
  });

  group('paired Mac offline queue and cancel', () {
    testWidgets('queued message shows Saved on this phone and cancels back to draft', (t) async {
      final h = _Harness()..workspace = 'mac:mac1';
      h.onSend = (args, _) => throw PlatformException(code: 'chat_send_failed');
      await h.mount(t);
      await h.type(t, 'queued hello');
      await h.send(t);
      await h.settle(t);
      expect(find.text('Saved on this phone'), findsOneWidget);
      expect(h.outboxItems(), hasLength(1));
      expect(h.composerText(t), isEmpty);
      await t.tap(find.text('Cancel'));
      await h.settle(t);
      expect(h.outboxItems(), isEmpty);
      expect(h.composerText(t), 'queued hello');
      expect(h.drafts['mac:mac1/bot//a'], 'queued hello');
      expect(find.text('Saved on this phone'), findsNothing);
      expect(find.textContaining('restored as a draft'), findsOneWidget);
    });

    testWidgets('cancel never overwrites text the person is typing', (t) async {
      final h = _Harness()..workspace = 'mac:mac1';
      h.onSend = (args, _) => throw PlatformException(code: 'chat_send_failed');
      await h.mount(t);
      await h.type(t, 'original queued');
      await h.send(t);
      await h.settle(t);
      await h.type(t, 'new typing');
      await t.tap(find.text('Cancel'));
      await h.settle(t);
      expect(h.composerText(t), 'new typing');
      expect(find.textContaining('current draft was kept'), findsOneWidget);
      await t.tap(find.text('Append'));
      await h.settle(t);
      expect(h.composerText(t), 'new typing\n\noriginal queued');
      expect(h.drafts['mac:mac1/bot//a'], 'new typing\n\noriginal queued');
    });

    testWidgets('delivered receipt wins over cancel and keeps no draft copy', (t) async {
      final h = _Harness()..workspace = 'mac:mac1';
      h.onSend = (args, _) => throw PlatformException(code: 'chat_send_failed');
      await h.mount(t);
      await h.type(t, 'raced');
      await h.send(t);
      await h.settle(t);
      // The receipt removed the outbox item while the UI still showed it.
      final item = h.outboxItems().single;
      h.messages = [
        {'id': 'm-raced', 'role': 'user', 'kind': 'text', 'text': 'raced', 'sendId': item['id']},
      ];
      h.outbox.records.clear();
      await t.tap(find.text('Cancel'));
      await h.settle(t);
      expect(find.textContaining('Already delivered. The receipt was kept.'), findsOneWidget);
      expect(h.composerText(t), isEmpty);
      expect(h.drafts['mac:mac1/bot//a'] ?? '', isEmpty);
      await t.pumpWidget(MaterialApp(
        home: FlutterChatPage(
            key: const ValueKey('reload-after-receipt'), botId: 'bot', threadId: 'a'),
      ));
      await h.settle(t);
      expect(find.text('Delivered'), findsOneWidget);
    });

    testWidgets('reconnect verifies a queued message before any resend and confirms it', (t) async {
      final h = _Harness()..workspace = 'mac:mac1';
      h.onSend = (args, _) => throw PlatformException(code: 'chat_send_failed');
      h.onVerify = (args, _) => throw PlatformException(code: 'offline');
      await h.mount(t);
      await h.type(t, 'already arrived');
      await h.send(t);
      await h.settle(t);
      expect(h.outboxItems(), hasLength(1));
      final sendsBefore = h.sent.length;
      final item = h.outboxItems().single;
      h.onVerify = (args, _) => {'ok': true, 'state': 'confirmed', 'messageId': 'm-arrived'};
      await t.pumpWidget(MaterialApp(
        home: FlutterChatPage(
            key: const ValueKey('reconnected'), botId: 'bot', threadId: 'a'),
      ));
      await h.settle(t);
      expect(h.sent.length, sendsBefore);
      expect(h.outboxItems(), isEmpty);
      expect(find.text('Pending confirmation'), findsNothing);
      expect(find.text('Saved on this phone'), findsNothing);
      expect(find.textContaining('Offline messages delivered'), findsOneWidget);
      final stored = h.widgetState.values
          .expand((state) => (state['entries'] as List? ?? const []))
          .whereType<Map>()
          .where((row) => row['sendId'] == item['id']);
      expect(stored, isNotEmpty);
      expect(stored.any((row) => row['status'] == 'delivered'), isTrue);
    });

    testWidgets('unsupported verification keeps the outbox item pending instead of resending', (t) async {
      final h = _Harness()..workspace = 'mac:mac1';
      var fail = true;
      h.onSend = (args, _) => fail
          ? throw PlatformException(code: 'chat_send_failed')
          : {'ok': true, 'threadId': 'a', 'message': {'id': 'm2', 'sendId': args['sendId']}};
      h.onVerify = (args, _) => throw MissingPluginException();
      await h.mount(t);
      await h.type(t, 'retry me');
      await h.send(t);
      await h.settle(t);
      expect(h.sent, hasLength(1));
      fail = false;
      // A reconnect reload triggers resumePairedOutbox with old verification.
      await t.pumpWidget(MaterialApp(home: FlutterChatPage(botId: 'bot', threadId: 'a', key: const ValueKey('reload'))));
      await h.settle(t);
      expect(h.sent, hasLength(1));
      expect(h.outboxItems(), hasLength(1));
      expect(find.text('Pending confirmation'), findsOneWidget);
    });
  });
}
