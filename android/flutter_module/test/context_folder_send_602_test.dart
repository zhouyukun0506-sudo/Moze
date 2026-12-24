import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmausbot_flutter/core/moze_bridge.dart';
import 'package:openmausbot_flutter/features/v060/v060.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final saved = <String, Object?>{};

  setUp(() {
    saved.clear();
    MozeContextFolderStore.shared.resetForTest();
    messenger.setMockMethodCallHandler(mozeFrontendChannel, (call) async {
      if (call.method == 'getWidgetState') return null;
      if (call.method == 'saveWidgetState') {
        final args = Map<String, Object?>.from(call.arguments as Map);
        saved['${args['key']}'] = args['state'];
        return null;
      }
      return null;
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(mozeFrontendChannel, null);
    MozeContextFolderStore.shared.resetForTest();
  });

  MozeSourceRef src(String thread, String msg) =>
      MozeSourceRef(workspace: 'local', threadId: thread, messageId: msg);

  group('602 item 19: context folder send selection and integrity', () {
    test(
        'two same-name different-content files stay distinct; order, byte size and digest match; unchecked/revoked never transfer',
        () {
      final store = MozeContextFolderStore.shared;
      final folder = store.createFolder('local', 'Synthetic materials');
      final first = store.addItem(
        workspace: 'local',
        folderId: folder.id,
        kind: MozeContextItemKind.file,
        title: 'report.txt',
        content: 'FIRST_CONTENT_ALPHA',
        fileName: 'report.txt',
        byteSize: 2000,
        source: src('thread-a', 'm1'),
      );
      final second = store.addItem(
        workspace: 'local',
        folderId: folder.id,
        kind: MozeContextItemKind.file,
        title: 'report.txt',
        content: 'SECOND_CONTENT_BETA',
        fileName: 'report.txt',
        byteSize: 1800,
        source: src('thread-b', 'm2'),
      );
      expect(first.duplicate, isFalse);
      expect(second.duplicate, isFalse,
          reason: 'same name different content/source must not merge');
      // Insertion prepends: latest first. Order must be stable and explicit.
      var f = store.activeFolderFor('local')!;
      expect(f.items.map((i) => i.id).toList(), [second.item.id, first.item.id]);
      // Add an unchecked object and a revoked object.
      final unchecked = store.addItem(
        workspace: 'local',
        folderId: folder.id,
        kind: MozeContextItemKind.file,
        title: 'private.txt',
        content: 'UNCHECKED_MUST_NOT_TRANSFER',
        fileName: 'private.txt',
        byteSize: 500,
        source: src('thread-c', 'm3'),
      );
      final revoked = store.addItem(
        workspace: 'local',
        folderId: folder.id,
        kind: MozeContextItemKind.excerpt,
        title: 'Revoked excerpt',
        content: 'REVOKED_MUST_NOT_TRANSFER',
        source: src('thread-d', 'm4'),
      );
      store.toggleItemSelected('local', folder.id, unchecked.item.id);
      store.updateItemVerification(
        workspace: 'local',
        folderId: folder.id,
        itemId: revoked.item.id,
        accessState: MozeSourceAccessState.revoked,
      );
      f = store.activeFolderFor('local')!;
      final revokedItem = f.items.firstWhere((i) => i.id == revoked.item.id);
      expect(revokedItem.selected, isFalse,
          reason: 'revoked item is deselected and cannot be sent');
      final preview = store.buildSendPreview(
        workspace: 'local',
        folderId: folder.id,
        recipientAssistant: 'Synthetic Assistant',
        recipientModelOrUnknown: null,
      );
      expect(preview.hasSendable, isTrue);
      expect(preview.blockedItems, isEmpty);
      expect(preview.selectedItems.map((i) => i.id).toList(),
          [second.item.id, first.item.id]);
      expect(preview.totalBytes, 3800);
      // Byte digests of outbound selected content match the source bytes.
      for (final item in preview.selectedItems) {
        final expected = mozeSha256Hex(item.content);
        expect(item.contentDigest, expected);
        expect(item.effectiveBytes, item.byteSize);
      }
      final outbound = store.buildOutboundContextText(preview);
      expect(outbound, contains('FIRST_CONTENT_ALPHA'));
      expect(outbound, contains('SECOND_CONTENT_BETA'));
      expect(outbound.indexOf('SECOND_CONTENT_BETA'),
          lessThan(outbound.indexOf('FIRST_CONTENT_ALPHA')),
          reason: 'explicit order must be preserved in the payload');
      expect(outbound, isNot(contains('UNCHECKED_MUST_NOT_TRANSFER')));
      expect(outbound, isNot(contains('REVOKED_MUST_NOT_TRANSFER')));
      expect(outbound, isNot(contains('thread-d')));
      expect(preview.recipientAssistant, 'Synthetic Assistant');
    });

    test(
        'version change needs reconfirm, over-limit blocks whole send without truncation, cross-workspace rejected',
        () {
      final store = MozeContextFolderStore.shared;
      final folder = store.createFolder('local', 'Synthetic limits');
      final a = store.addItem(
        workspace: 'local',
        folderId: folder.id,
        kind: MozeContextItemKind.excerpt,
        title: 'A',
        content: 'VERSION_ONE',
        source: src('t', 'm1'),
      );
      expect(
          () => store.addItem(
                workspace: 'local',
                folderId: folder.id,
                kind: MozeContextItemKind.excerpt,
                title: 'Cross',
                content: 'x',
                source: MozeSourceRef(workspace: 'mac:studio', threadId: 't'),
              ),
          throwsA(isA<StateError>()),
          reason: 'a mac workspace source cannot enter a local folder');
      // Version change -> needs reconfirm -> blocked, nothing sendable.
      store.updateItemVerification(
        workspace: 'local',
        folderId: folder.id,
        itemId: a.item.id,
        accessState: MozeSourceAccessState.available,
        latestContent: 'VERSION_TWO',
        newVersionLabel: 'v2',
      );
      var preview = store.buildSendPreview(
        workspace: 'local',
        folderId: folder.id,
        recipientAssistant: 'A',
        recipientModelOrUnknown: null,
      );
      expect(preview.blockedItems.map((i) => i.id), [a.item.id]);
      expect(preview.hasSendable, isFalse);
      expect(store.buildOutboundContextText(preview), isEmpty,
          reason: 'changed version is not silently sent as old/new content');
      // Confirm update then add oversized item -> over limit blocks all.
      store.confirmItemUpdate('local', folder.id, a.item.id);
      final big = store.addItem(
        workspace: 'local',
        folderId: folder.id,
        kind: MozeContextItemKind.file,
        title: 'big.bin',
        content: 'BIG',
        fileName: 'big.bin',
        byteSize: MozeContextFolderStore.maxSingleItemBytes + 1,
        source: src('t', 'm2'),
      );
      preview = store.buildSendPreview(
        workspace: 'local',
        folderId: folder.id,
        recipientAssistant: 'A',
        recipientModelOrUnknown: 'synthetic-model',
      );
      expect(preview.overLimit, isTrue);
      expect(preview.exceedingItemIds, contains(big.item.id));
      expect(preview.hasSendable, isFalse);
      expect(preview.recipientModelOrUnknown, 'synthetic-model');
      // Cancelling selection of the oversized item restores a valid send.
      store.toggleItemSelected('local', folder.id, big.item.id);
      preview = store.buildSendPreview(
        workspace: 'local',
        folderId: folder.id,
        recipientAssistant: 'A',
        recipientModelOrUnknown: null,
      );
      expect(preview.hasSendable, isTrue);
      expect(store.buildOutboundContextText(preview),
          contains('VERSION_TWO'));
      expect(store.buildOutboundContextText(preview), isNot(contains('BIG')));
    });
  });
}
