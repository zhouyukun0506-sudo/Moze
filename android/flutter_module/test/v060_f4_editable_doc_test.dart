import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/features/v060/v060.dart';

void main() {
  tearDown(() => MozeEditableDocStore.shared.resetForTest());

  test('EditableDoc restores single paragraph from older version & redacts export',
      () {
    final store = MozeEditableDocStore.shared;
    final doc = store.createFromSegments(
      workspace: 'local',
      title: 'Weekly Brief',
      segments: [
        (
          text: 'Para one original from /Users/alice/private/doc.md',
          source: const MozeSourceRef(
            workspace: 'local',
            threadId: 'thread_abc123',
            messageId: 'm1',
            displayTitle: 'Main Chat',
          ),
        ),
        (
          text: 'Para two original',
          source: null,
        ),
      ],
    );
    final v1 = doc.versions.first;

    store.updateMarkdown(
      'local',
      doc.id,
      markdown: 'Para one rewritten\n\nPara two edited',
      debounce: Duration.zero,
    );
    store.saveNamedVersion('local', doc.id, label: 'v2');

    final restored = store.restoreParagraphFromVersion(
      workspace: 'local',
      docId: doc.id,
      paragraphIndex: 0,
      fromVersionId: v1.versionId,
    );
    expect(restored, isNotNull);
    expect(restored!.paragraphs[0].text, contains('Para one original'));
    expect(restored.paragraphs[1].text, 'Para two edited');

    final mdWithSources = store.buildExportPreview(
      restored,
      format: 'md',
      includeSources: true,
    );
    expect(mdWithSources, isNot(contains('/Users/alice')));
    expect(mdWithSources, contains('[local-path]'));
    expect(mdWithSources, contains('Main Chat'));

    final mdNoSources = store.buildExportPreview(
      restored,
      format: 'md',
      includeSources: false,
    );
    expect(mdNoSources, isNot(contains('Main Chat')));
  });

  testWidgets('MozeEditableDocView shows UI 7 status chip & UI 6 return banner',
      (tester) async {
    final store = MozeEditableDocStore.shared;
    final doc = store.createFromSegments(
      workspace: 'local',
      title: 'Draft Title',
      segments: [
        (
          text: 'Paragraph body',
          source: const MozeSourceRef(
            workspace: 'local',
            threadId: 't1',
            messageId: 'm1',
            displayTitle: 'Chat 1',
          ),
        ),
      ],
    );
    MozeSourceRef? jumped;

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: MozeEditableDocView(
          store: store,
          workspaceScope: 'local',
          docId: doc.id,
          onClose: () {},
          onJumpToSource: (s) => jumped = s,
        ),
      ),
    ));

    expect(find.byTooltip('Version history'), findsOneWidget);
    await tester.tap(find.byTooltip('Preview & citations'));
    await tester.pump();
    await tester.tap(find.text('Chat 1'));
    await tester.pump();
    expect(jumped?.messageId, 'm1');
    expect(find.text('Back to paragraph 1'), findsOneWidget);
  });
}
