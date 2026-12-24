import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/features/v060/v060.dart';

void main() {
  tearDown(() => MozeCompareStagingController.shared.clear());

  test('mozeAlignAndDiff aligns blocks, diffs tokens, and synthesizes provenance', () {
    const c1 = MozeCompareCandidate(
      id: 'c1',
      workspace: 'local',
      threadId: 't1',
      messageId: 'm1',
      threadTitle: 'Plan',
      assistantName: 'Helper A',
      timestampMs: 1000,
      text: '# Heading\n\nBudget is 120 USD.\n\n```dart\nprint(1);\n```',
    );
    const c2 = MozeCompareCandidate(
      id: 'c2',
      workspace: 'local',
      threadId: 't2',
      messageId: 'm2',
      threadTitle: 'Plan B',
      assistantName: 'Helper B',
      timestampMs: 2000,
      text: '# Heading\n\nBudget is 180 EUR.\n\n```dart\nprint(1);\n```',
    );

    final session = MozeCompareSessionState(left: c1, right: c2);
    expect(session.result.changeCount, 1);
    final diffIdx = session.result.diffIndices.single;
    session.picks[diffIdx] = MozeComparePick.right;
    final segments = session.buildSynthesis();
    expect(segments.length, 3);
    expect(segments[1].source.threadId, 't2');
    expect(session.synthesizeMarkdown(), contains('180 EUR'));
    session.swapSides();
    expect(session.left.id, 'c2');
  });

  testWidgets('MozeCompareStagingBar and MozeComparePane render diff counter & picks',
      (tester) async {
    const c1 = MozeCompareCandidate(
      id: 'a',
      workspace: 'local',
      threadId: 't1',
      messageId: 'm1',
      threadTitle: 'Thread A',
      assistantName: 'Alpha',
      timestampMs: 100,
      text: 'Alpha line\n\nValue is 10.',
    );
    const c2 = MozeCompareCandidate(
      id: 'b',
      workspace: 'local',
      threadId: 't2',
      messageId: 'm2',
      threadTitle: 'Thread B',
      assistantName: 'Beta',
      timestampMs: 200,
      text: 'Alpha line\n\nValue is 20.',
    );
    MozeCompareStagingController.shared.stageFirst(c1);
    final session = MozeCompareSessionState(left: c1, right: c2);
    var docCreated = false;

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Column(
          children: [
            MozeCompareStagingBar(
              staged: MozeCompareStagingController.shared.first!,
              onClear: MozeCompareStagingController.shared.clear,
            ),
            Expanded(
              child: MozeComparePane(
                session: session,
                onClose: () {},
                onJumpToSource: (_) {},
                onCreateEditableDoc: (_, __, ___) async {
                  docCreated = true;
                },
              ),
            ),
          ],
        ),
      ),
    ));

    expect(find.textContaining('1 selected'), findsOneWidget);
    expect(find.text('Diff 1 / 1'), findsOneWidget);
    await tester.tap(find.text('Open as Editable Doc'));
    await tester.pump();
    expect(docCreated, isTrue);
  });
}
