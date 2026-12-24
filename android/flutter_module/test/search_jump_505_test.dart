import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/core/moze_bridge.dart';
import 'package:openmausbot_flutter/main.dart' show FlutterChatPage;
import 'package:openmausbot_flutter/productivity_501.dart';
import 'package:openmausbot_flutter/workspace_scope.dart';

const _front = MethodChannel('com.openmausbot.android/frontend');
const _local = {'mode': 'local', 'workspaceEpoch': 3, 'label': 'Test Mac'};

class _JumpHarness {
  List<Map<String, Object?>> messages = [];
  final widgetState = <String, Map<String, Object?>>{};
  FutureOr<Object?> Function(Map<String, Object?>, int call)? onLoadMessages;
  bool throwMissingOnLoad = false;
  int loadCalls = 0;
  final loadArgs = <Map<String, Object?>>[];

  Future<Object?> onCall(MethodCall call) async {
    final args = call.arguments is Map
        ? Map<String, Object?>.from(call.arguments as Map)
        : <String, Object?>{};
    switch (call.method) {
      case 'getActiveWorkspace':
        return _local;
      case 'getChatSnapshot':
        return {
          'ownerName': 'Scout',
          'botId': 'bot',
          'groupId': '',
          'threadId': 'a',
          'threads': [
            {'threadId': 'a', 'title': 'Alpha'},
          ],
          'messages': messages,
          'busy': false,
        };
      case 'getChatDraft':
        return '';
      case 'getChatAttachmentsDraft':
        return const [];
      case 'getWidgetState':
        final raw = widgetState[args['key']];
        return raw == null ? <String, Object?>{} : jsonDecode(jsonEncode(raw)) as Map<String, Object?>;
      case 'saveWidgetState':
        widgetState[args['key'] as String] =
            Map<String, Object?>.from(jsonDecode(jsonEncode(args['state'])) as Map);
        return args['state'];
      case 'loadChatMessages':
        loadCalls++;
        loadArgs.add(args);
        if (throwMissingOnLoad) throw MissingPluginException();
        if (onLoadMessages != null) return onLoadMessages!(args, loadCalls - 1);
        return {'messages': messages, 'hasMore': false};
      default:
        return null;
    }
  }

  Future<void> mount(WidgetTester t, {String? initialMessageId}) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(420, 760);
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(_front, onCall);
    addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(_front, null));
    await t.pumpWidget(MaterialApp(
      home: FlutterChatPage(
        key: ObjectKey(this),
        botId: 'bot',
        threadId: 'a',
        initialMessageId: initialMessageId,
      ),
    ));
    await settle(t);
  }

  Future<void> settle(WidgetTester t) async {
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    await t.pump();
  }
}

Map<String, Object?> _msg(String id, String text, {String role = 'bot'}) => {
      'id': id,
      'role': role,
      'kind': 'text',
      'text': text,
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  test('origin metadata and labels show source device and workspace', () {
    final local = mozeSearchHitOrigin({
      'source': 'local',
      'workspaceScope': 'local',
      'workspaceLabel': 'Test Mac',
      'sourceKind': 'local',
      'sourceDeviceId': 'local',
      'sourceDeviceLabel': 'Test Mac',
      'kind': 'message',
    });
    expect(local.fromPhone, isFalse);
    expect(local.deviceLabel, 'Test Mac');
    expect(local.workspaceLabel, 'Test Mac');

    final phone = mozeSearchHitOrigin({
      'deviceId': 'phone1',
      'grantId': 'grant',
      'source': 'phone:phone1',
      'sourceKind': 'phone',
      'sourceDeviceId': 'phone1',
      'sourceDeviceLabel': 'Ethan Phone',
      'workspaceScope': 'phone:phone1',
      'workspaceLabel': 'Ethan Phone',
      'kind': 'message',
    });
    expect(phone.fromPhone, isTrue);
    expect(phone.deviceLabel, 'Ethan Phone');
    expect(mozeSearchOriginDeviceText(phone, chinese: false), 'Ethan Phone');
    expect(mozeSearchOriginWorkspaceText(phone, chinese: false), 'Ethan Phone');

    final legacy = mozeSearchHitOrigin({'source': 'mac:mac1', 'kind': 'file'},
        fallbackWorkspaceLabel: 'Office Mac');
    expect(legacy.sourceKind, 'mac');
    expect(legacy.deviceId, 'mac1');
    expect(legacy.deviceLabel, 'Office Mac');
    expect(legacy.workspaceLabel, 'Office Mac');
  });

  testWidgets('origin label widget renders device, workspace and kind at 200% text',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: const TextScaler.linear(2)),
        child: child!,
      ),
      home: Scaffold(
        body: MozeSearchOriginLabel(
          hit: const {
            'source': 'phone:phone1',
            'sourceKind': 'phone',
            'sourceDeviceId': 'phone1',
            'sourceDeviceLabel': 'Ethan Phone',
            'workspaceScope': 'phone:phone1',
            'workspaceLabel': 'Ethan Phone',
            'kind': 'message',
          },
        ),
      ),
    ));
    expect(find.textContaining('Ethan Phone'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('search term, filters and scroll offset survive per workspace without leaking', () {
    MozeSearchSessionStore.clear();
    final first = MozeSearchSessionStore.of('local');
    first
      ..query = 'physics'
      ..filter = 'message'
      ..origin = 'any'
      ..scrollOffset = 124.5;
    final returned = MozeSearchSessionStore.of('local');
    expect(returned.query, 'physics');
    expect(returned.filter, 'message');
    expect(returned.scrollOffset, 124.5);
    final other = MozeSearchSessionStore.of('mac:other');
    expect(other.query, isEmpty);
    expect(other.scrollOffset, 0);
    MozeSearchSessionStore.clear();
  });

  test('search failures distinguish revoked permission, deleted message and partial source', () async {
    final owner = WorkspaceScope.acquire();
    addTearDown(() => WorkspaceScope.release(owner));
    messenger.setMockMethodCallHandler(_front, (call) async {
      switch (call.method) {
        case 'getActiveWorkspace':
          return _local;
        case 'searchMessages':
          throw PlatformException(code: 'permission_denied');
        case 'getSurfaceSnapshot':
          return {'workspaceRoot': '/test', 'files': []};
        case 'mozeWorkbench':
          return {
            'tasks': [
              {'title': 'June plan', 'botId': 'b', 'threadId': 't'},
            ],
          };
        default:
          throw MissingPluginException();
      }
    });
    final ticket = (await WorkspaceScope.capture())!;
    final page = await mozeSearchWorkspace('June', ticket, () => true);
    expect(page.unavailable, contains('message'));
    expect(page.permissionRevoked, isTrue);
    expect(page.failures.first.permissionDenied, isTrue);
    expect(page.hits.single['kind'], 'task');
    expect(page.hits.single['workspaceLabel'], 'Test Mac');
    expect(page.hits.single['sourceDeviceLabel'], 'Test Mac');
    final partial = mozeSearchIssueText(
        MozeSearchIssue(MozeSearchIssueKind.partialSource, sources: ['message']),
        chinese: false);
    expect(partial, contains('Some sources could not be searched'));
    final revoked = mozeSearchIssueText(
        mozeSearchIssueFromError(FormatException('grant')),
        chinese: false);
    final deleted = mozeSearchIssueText(
        mozeSearchIssueFromError(PlatformException(code: 'message_not_found')),
        chinese: false);
    expect(revoked, contains('Access was revoked'));
    expect(deleted, contains('no longer in the conversation'));
    expect(revoked, isNot(deleted));
    expect(
      mozeSearchIssueFromError(MissingPluginException()).kind,
      MozeSearchIssueKind.hostUnsupported,
    );
    messenger.setMockMethodCallHandler(_front, null);
  });

  testWidgets('initial search target beyond first page loads around it, highlights briefly, and clears highlight',
      (tester) async {
    final h = _JumpHarness()
      ..messages = [
        for (var i = 10; i < 24; i++) _msg('m$i', 'latest message $i', role: i % 3 == 0 ? 'user' : 'bot'),
      ];
    h.onLoadMessages = (args, _) {
      if (args['around'] == 'm2') {
        return {
          'messages': [
            _msg('m1', 'older one'),
            _msg('m2', 'the exact target'),
            _msg('m3', 'nearby reply'),
          ],
          'hasMore': true,
          'activeLeafId': 'm3',
        };
      }
      return {'messages': <Object?>[], 'hasMore': false};
    };
    await h.mount(tester, initialMessageId: 'm2');
    expect(h.loadArgs.first['around'], 'm2');
    expect(find.text('the exact target'), findsOneWidget);
    final highlight = find.byKey(const ValueKey('message-highlight-m2'));
    expect(highlight, findsOneWidget);
    expect(tester.widget<MozeMessageHighlight>(highlight).active, isTrue);
    await tester.pump(const Duration(seconds: 2));
    expect(tester.widget<MozeMessageHighlight>(highlight).active, isFalse);
  });

  testWidgets('history pagination walks older pages until the target is found', (tester) async {
    final h = _JumpHarness()
      ..messages = [
        _msg('m4', 'latest four'),
        _msg('m5', 'latest five'),
      ];
    h.onLoadMessages = (args, _) {
      if (args.containsKey('around')) {
        return {'messages': <Object?>[], 'hasMore': true};
      }
      if (args['before'] == 'm4') {
        return {
          'messages': [
            _msg('m1', 'old one'),
            _msg('m2', 'target after pagination'),
            _msg('m3', 'old three'),
          ],
          'hasMore': false,
        };
      }
      return {'messages': <Object?>[], 'hasMore': false};
    };
    await h.mount(tester, initialMessageId: 'm2');
    expect(h.loadCalls, greaterThanOrEqualTo(2));
    expect(h.loadArgs.any((a) => a['before'] == 'm4'), isTrue);
    expect(find.text('target after pagination'), findsOneWidget);
    final highlight = find.byKey(const ValueKey('message-highlight-m2'));
    expect(tester.widget<MozeMessageHighlight>(highlight).active, isTrue);
  });

  testWidgets('target deep inside a long history window scrolls into view and highlights',
      (tester) async {
    final h = _JumpHarness()..messages = [_msg('latest', 'newest message')];
    h.onLoadMessages = (args, _) {
      if (args['around'] == 'm2') {
        return {
          'messages': [
            for (var i = 1; i <= 80; i++)
              _msg('m$i', i == 2 ? 'deep target message' : 'history row $i',
                  role: i % 2 == 0 ? 'user' : 'bot'),
          ],
          'hasMore': true,
        };
      }
      return {'messages': <Object?>[], 'hasMore': false};
    };
    await h.mount(tester, initialMessageId: 'm2');
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    final highlight = find.byKey(const ValueKey('message-highlight-m2'));
    expect(highlight, findsOneWidget);
    expect(tester.widget<MozeMessageHighlight>(highlight).active, isTrue);
    expect(find.text('deep target message'), findsOneWidget);
  });

  testWidgets('deleted message, revoked permission and old host are explained separately',
      (tester) async {
    final deleted = _JumpHarness()
      ..messages = [_msg('m1', 'latest')]
      ..onLoadMessages = (args, _) => throw PlatformException(code: 'message_not_found');
    await deleted.mount(tester, initialMessageId: 'gone');
    expect(find.text('This message is no longer in the conversation.'), findsOneWidget);

    final revoked = _JumpHarness()
      ..messages = [_msg('m1', 'latest')]
      ..onLoadMessages = (args, _) => throw PlatformException(code: 'chat_access_revoked');
    await revoked.mount(tester, initialMessageId: 'gone');
    expect(find.textContaining('Access was revoked'), findsOneWidget);

    final oldHost = _JumpHarness()
      ..messages = [_msg('m1', 'latest'), _msg('m2', 'still latest')];
    // An older host ignores around/before and returns the same newest page.
    oldHost.onLoadMessages = (args, _) => {'messages': oldHost.messages, 'hasMore': false};
    await oldHost.mount(tester, initialMessageId: 'old-target');
    expect(find.textContaining('cannot load older history'), findsOneWidget);
    expect(tester.takeException(), isNull);
    messenger.setMockMethodCallHandler(_front, null);
  });

  testWidgets('MozeMessageHighlight honors reduced motion without overflow at 200%',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(disableAnimations: true, textScaler: const TextScaler.linear(2)),
        child: child!,
      ),
      home: const Scaffold(
        body: MozeMessageHighlight(
          active: true,
          highlightKey: ValueKey('hl'),
          child: Text('Highlighted message content'),
        ),
      ),
    ));
    final box = tester.widget<AnimatedContainer>(find.byKey(const ValueKey('hl')));
    expect(box.duration, Duration.zero);
    expect(tester.takeException(), isNull);
  });
}
