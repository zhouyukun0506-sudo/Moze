import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/core/moze_bridge.dart';
import 'package:openmausbot_flutter/main.dart';
import 'package:openmausbot_flutter/widgets/moze_chat_composer.dart';

class _AttachmentHarness {
  final drafts = <String, String>{};
  final attachmentDrafts = <String, List<Map<String, Object?>>>{};
  final widgetState = <String, Map<String, Object?>>{};
  final checkStates = <String, String>{};
  bool attachmentsEndpointFails = false;
  bool checkPermissionThrows = false;
  bool checkUnsupported = false;
  List<Map<String, Object?>> picked = const [];
  int sends = 0;
  int checkCalls = 0;

  String keyFor(Map<String, Object?> args) =>
      '${args['draftWorkspace']}/${args['botId'] ?? ''}/${args['groupId'] ?? ''}/${args['threadId'] ?? ''}';

  Future<Object?> onCall(MethodCall call) async {
    final args = call.arguments is Map
        ? Map<String, Object?>.from(call.arguments as Map)
        : <String, Object?>{};
    switch (call.method) {
      case 'getActiveWorkspace':
        return {'mode': 'local', 'workspaceEpoch': 1};
      case 'getChatSnapshot':
        return {
          'ownerName': 'Scout',
          'botId': 'bot',
          'groupId': '',
          'threadId': args['threadId'] ?? 'a',
          'threads': [
            {'threadId': 'a', 'title': 'Alpha'},
            {'threadId': 'b', 'title': 'Beta'},
          ],
          'messages': <Object?>[],
          'busy': false,
        };
      case 'getChatDraft':
        return drafts[keyFor(args)] ?? '';
      case 'saveChatDraft':
        drafts[keyFor(args)] = '${args['text'] ?? ''}';
        return null;
      case 'getChatAttachmentsDraft':
        if (attachmentsEndpointFails) {
          throw PlatformException(code: 'draft_unreadable');
        }
        return attachmentDrafts[keyFor(args)] ?? const [];
      case 'saveChatAttachmentsDraft':
        attachmentDrafts[keyFor(args)] = [
          for (final row in (args['attachments'] as List? ?? const []))
            Map<String, Object?>.from(row as Map),
        ];
        return null;
      case 'checkChatAttachments':
        checkCalls++;
        if (checkPermissionThrows) {
          throw PlatformException(code: 'permission_denied');
        }
        if (checkUnsupported) throw MissingPluginException();
        return [
          for (final row in (args['attachments'] as List? ?? const []))
            if (row is Map)
              {
                'id': row['id'],
                'state': checkStates[row['id']] ?? 'ok',
              },
        ];
      case 'getChatDraftThumbnail':
        return null;
      case 'pickChatAttachments':
        return picked;
      case 'getWidgetState':
        final raw = widgetState[args['key']];
        return raw == null ? <String, Object?>{} : jsonDecode(jsonEncode(raw)) as Map<String, Object?>;
      case 'saveWidgetState':
        widgetState[args['key'] as String] =
            Map<String, Object?>.from(jsonDecode(jsonEncode(args['state'])) as Map);
        return args['state'];
      case 'sendChatMessage':
        sends++;
        return {'ok': true, 'threadId': args['threadId'], 'message': {'id': 'sent-$sends'}};
      default:
        return null;
    }
  }

  Future<void> mount(WidgetTester t, {String thread = 'a'}) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(500, 980);
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(mozeFrontendChannel, onCall);
    addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(mozeFrontendChannel, null));
    await t.pumpWidget(MaterialApp(
      home: FlutterChatPage(botId: 'bot', threadId: thread),
    ));
    await settle(t);
  }

  Future<void> settle(WidgetTester t) async {
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    await t.pump();
  }

  String composerText(WidgetTester t) =>
      t.widget<TextField>(find.byType(TextField).first).controller!.text;
}

const _badFile = {'id': 'bad-file', 'kind': 'file', 'name': 'moved.txt', 'path': '/old/moved.txt'};
const _goodFile = {'id': 'good', 'kind': 'file', 'name': 'keep.txt', 'path': '/old/keep.txt'};
const _badImage = {'id': 'bad-image', 'kind': 'image', 'name': 'photo.jpg', 'path': '/old/photo.jpg'};
const _newFile = {'id': 'new', 'kind': 'file', 'name': 'fresh.txt', 'path': '/new/fresh.txt'};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(mozeFrontendChannel, null));

  testWidgets('invalid draft attachments are marked per item while text and valid attachments remain', (t) async {
    final h = _AttachmentHarness();
    h.drafts['local/bot//a'] = 'draft text stays';
    h.attachmentDrafts['local/bot//a'] = [
      Map<String, Object?>.from(_badFile),
      Map<String, Object?>.from(_goodFile),
      Map<String, Object?>.from(_badImage),
    ];
    h.checkStates['id:bad-file'] = 'missing';
    h.checkStates['id:bad-image'] = 'permission';
    await h.mount(t);
    expect(h.composerText(t), 'draft text stays');
    expect(find.text('moved.txt'), findsOneWidget);
    expect(find.text('keep.txt'), findsOneWidget);
    expect(find.text('photo.jpg'), findsOneWidget);
    expect(find.text('File moved or missing'), findsOneWidget);
    expect(find.text('No read permission'), findsOneWidget);

    // Changed text keeps the per-item statuses and never drops the draft.
    await t.enterText(find.byType(TextField).first, 'draft text edited');
    await t.pump();
    expect(find.text('File moved or missing'), findsOneWidget);
    expect(find.text('No read permission'), findsOneWidget);

    // Sending is blocked until the invalid items are replaced or removed.
    await t.tap(find.byTooltip('Send'));
    await h.settle(t);
    expect(h.sends, 0);
    expect(find.textContaining('Replace or remove unavailable attachments'), findsOneWidget);
    expect(h.composerText(t), 'draft text edited');

    // Re-select replaces only that attachment, keeping order and text.
    h.picked = [Map<String, Object?>.from(_newFile)];
    await t.tap(find.text('Replace').first);
    await h.settle(t);
    expect(h.composerText(t), 'draft text edited');
    expect(find.text('moved.txt'), findsNothing);
    expect(find.text('fresh.txt'), findsOneWidget);
    expect(find.text('keep.txt'), findsOneWidget);
    expect(find.text('photo.jpg'), findsOneWidget);
    expect(h.attachmentDrafts['local/bot//a']!.map((e) => e['name']),
        ['fresh.txt', 'keep.txt', 'photo.jpg']);

    // Remove the other invalid item, then the draft can send.
    final invalidImage = find.byKey(const ValueKey('invalid-attachment-id:bad-image'));
    expect(invalidImage, findsOneWidget);
    await t.ensureVisible(invalidImage);
    await t.pumpAndSettle();
    await t.tap(find.descendant(of: invalidImage, matching: find.byType(IconButton)));
    await h.settle(t);
    expect(find.text('photo.jpg'), findsNothing);
    expect(h.attachmentDrafts['local/bot//a']!.map((e) => e['name']),
        ['fresh.txt', 'keep.txt']);
    await t.tap(find.byTooltip('Send'));
    await h.settle(t);
    expect(h.sends, 1);
    expect(h.composerText(t), isEmpty);
  });

  testWidgets('temporary permission loss is revalidated on resume and recovered without dropping data', (t) async {
    final h = _AttachmentHarness();
    h.drafts['local/bot//a'] = 'with permission issue';
    h.attachmentDrafts['local/bot//a'] = [Map<String, Object?>.from(_badFile)];
    h.checkStates['id:bad-file'] = 'permission';
    await h.mount(t);
    expect(find.text('No read permission'), findsOneWidget);
    expect(h.composerText(t), 'with permission issue');
    h.checkStates['id:bad-file'] = 'ok';
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await h.settle(t);
    expect(find.text('No read permission'), findsNothing);
    expect(find.text('moved.txt'), findsOneWidget);
    expect(find.text('Replace'), findsNothing);
    expect(h.composerText(t), 'with permission issue');
  });

  testWidgets('a failed attachment record still restores text; switching chats and back keeps statuses', (t) async {
    final h = _AttachmentHarness();
    h.attachmentsEndpointFails = true;
    h.drafts['local/bot//a'] = 'text must survive';
    await h.mount(t);
    expect(h.composerText(t), 'text must survive');
    expect(find.textContaining('Some draft attachments could not be restored'), findsOneWidget);
    h.attachmentsEndpointFails = false;
    h.attachmentDrafts['local/bot//a'] = [
      Map<String, Object?>.from(_goodFile),
      Map<String, Object?>.from(_badFile),
    ];
    h.checkStates['id:bad-file'] = 'missing';
    await t.tap(find.byKey(const ValueKey('chat-toolbar-threads')));
    await h.settle(t);
    await t.tap(find.text('Beta').last);
    await h.settle(t);
    expect(find.text('moved.txt'), findsNothing);
    await t.tap(find.byKey(const ValueKey('chat-toolbar-threads')));
    await h.settle(t);
    await t.tap(find.text('Alpha').last);
    await h.settle(t);
    expect(find.text('moved.txt'), findsOneWidget);
    expect(find.text('File moved or missing'), findsOneWidget);
    expect(find.text('keep.txt'), findsOneWidget);
    expect(h.composerText(t), 'text must survive');
  });

  test('validation fallback and permission failure are explicit and per-item', () async {
    messenger.setMockMethodCallHandler(mozeFrontendChannel, (call) async {
      if (call.method == 'checkChatAttachments') throw MissingPluginException();
      if (call.method == 'getChatDraftThumbnail') return null;
      throw MissingPluginException();
    });
    final fallback = await validateMozeDraftAttachments(
      workspace: 'local',
      botId: 'bot',
      groupId: '',
      threadId: 'a',
      attachments: [
        Map<String, Object?>.from(_goodFile),
        Map<String, Object?>.from(_badImage),
      ],
    );
    expect(fallback['id:good']!.ok, isTrue);
    expect(fallback['id:bad-image']!.issue, MozeAttachmentIssue.unreadable);

    messenger.setMockMethodCallHandler(mozeFrontendChannel, (call) async {
      if (call.method == 'checkChatAttachments') {
        throw PlatformException(code: 'permission_denied');
      }
      throw MissingPluginException();
    });
    final denied = await validateMozeDraftAttachments(
      workspace: 'local',
      botId: 'bot',
      groupId: '',
      threadId: 'a',
      attachments: [Map<String, Object?>.from(_goodFile)],
    );
    expect(denied['id:good']!.issue, MozeAttachmentIssue.permissionDenied);
    final first = Map<String, Object?>.from(_badFile);
    final second = Map<String, Object?>.from(_goodFile);
    expect(
      mozeReplaceDraftAttachment(
        [first, second],
        first,
        [Map<String, Object?>.from(_newFile)],
      ).map((e) => e['name']),
      ['fresh.txt', 'keep.txt'],
    );
  });
}
