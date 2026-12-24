import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/features/v060/v060.dart';

void main() {
  tearDown(() => MozeContextFolderStore.shared.resetForTest());

  test('Context folder enforces workspace isolation, dedup rules & revoked send block',
      () {
    final store = MozeContextFolderStore.shared;
    final folder = store.createFolder('local', 'Friday Prep');

    expect(
      () => store.addItem(
        workspace: 'local',
        folderId: folder.id,
        kind: MozeContextItemKind.excerpt,
        title: 'Cross',
        content: 'Forbidden',
        source: const MozeSourceRef(workspace: 'mac:peer1', threadId: 't1'),
      ),
      throwsStateError,
    );

    final a1 = store.addItem(
      workspace: 'local',
      folderId: folder.id,
      kind: MozeContextItemKind.file,
      title: 'report.txt',
      content: 'first content',
      fileName: 'report.txt',
      source: const MozeSourceRef(
        workspace: 'local',
        threadId: 't1',
        messageId: 'm1',
        displayFileName: 'report.txt',
      ),
    );
    final a2SameNameDiffContent = store.addItem(
      workspace: 'local',
      folderId: folder.id,
      kind: MozeContextItemKind.file,
      title: 'report.txt',
      content: 'second different content',
      fileName: 'report.txt',
      source: const MozeSourceRef(
        workspace: 'local',
        threadId: 't1',
        messageId: 'm2',
        displayFileName: 'report.txt',
      ),
    );
    expect(a1.duplicate, isFalse);
    expect(a2SameNameDiffContent.duplicate, isFalse);

    // Content change sets needsReconfirm and blocks send until user re-confirms.
    store.updateItemVerification(
      workspace: 'local',
      folderId: folder.id,
      itemId: a2SameNameDiffContent.item.id,
      accessState: MozeSourceAccessState.available,
      latestContent: 'updated second content',
    );
    final blockedPreview = store.buildSendPreview(
      workspace: 'local',
      folderId: folder.id,
      recipientAssistant: 'Writer',
    );
    expect(blockedPreview.hasSendable, isFalse);
    expect(blockedPreview.blockedItems.length, 1);

    // Revoking permission unselects the item automatically so it cannot be sent.
    store.updateItemVerification(
      workspace: 'local',
      folderId: folder.id,
      itemId: a2SameNameDiffContent.item.id,
      accessState: MozeSourceAccessState.revoked,
    );
    final okPreview = store.buildSendPreview(
      workspace: 'local',
      folderId: folder.id,
      recipientAssistant: 'Writer',
    );
    expect(okPreview.hasSendable, isTrue);
    final outbound = store.buildOutboundContextText(okPreview);
    expect(outbound, contains('first content'));
    expect(outbound, isNot(contains('second different content')));
  });

  testWidgets('MozeComposerContextSummaryBar renders excerpt and file counts',
      (tester) async {
    final store = MozeContextFolderStore.shared;
    final folder = store.createFolder('local', 'Prep');
    store.addItem(
      workspace: 'local',
      folderId: folder.id,
      kind: MozeContextItemKind.excerpt,
      title: 'Note 1',
      content: 'Body 1',
      source: const MozeSourceRef(workspace: 'local', threadId: 't1'),
    );
    final preview = store.buildSendPreview(
      workspace: 'local',
      folderId: folder.id,
      recipientAssistant: 'MozeBot',
    );

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: MozeComposerContextSummaryBar(
          assistantName: 'MozeBot',
          preview: preview,
          onInspect: () {},
          onClearFolder: () {},
        ),
      ),
    ));

    expect(find.textContaining('To MozeBot (Model unknown) · 1 excerpts · 0 files'), findsOneWidget);
  });
}
