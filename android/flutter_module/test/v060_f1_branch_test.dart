import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/features/v060/v060.dart';

void main() {
  test('MozeBranchTree builds depth, bounds indent, and finds origin & siblings', () {
    final tree = MozeBranchTree.build([
      {'threadId': 't0', 'title': 'Main topic', 'updatedAt': 100},
      {
        'threadId': 't1',
        'title': 'Cost branch',
        'updatedAt': 200,
        'origin': {'threadId': 't0', 'messageId': 'm2'},
      },
      {
        'threadId': 't2',
        'title': 'Deep sub-branch',
        'updatedAt': 300,
        'origin': {'threadId': 't1', 'messageId': 'm5'},
      },
      {
        'threadId': 't3',
        'title': 'Level 3',
        'updatedAt': 400,
        'origin': {'threadId': 't2', 'messageId': 'm7'},
      },
      {
        'threadId': 't4',
        'title': 'Level 4 capped indent',
        'updatedAt': 500,
        'origin': {'threadId': 't3', 'messageId': 'm9'},
      },
    ]);

    expect(tree.flattened.length, 5);
    expect(tree.byId['t4']!.depth, 4);
    expect(tree.byId['t4']!.visualIndentPx(14), 42.0);
    expect(tree.branchesAtMessage('t0', 'm2').map((n) => n.threadId), ['t1']);
    expect(tree.ancestorsOf('t2').map((n) => n.threadId), ['t0', 't1', 't2']);
    expect(tree.isOriginMissing('t1', {'m1', 'm2'}), isFalse);
    expect(
      tree.isOriginMissing('t1', {'m1', 'm3'}, visibleMessagesThreadId: 't0'),
      isTrue,
    );
    expect(
      tree.isOriginMissing('t1', {'m1', 'm3'}, visibleMessagesThreadId: 't1'),
      isFalse,
    );
    final orphanTree = MozeBranchTree.build([
      {
        'threadId': 't_orphan',
        'title': 'Orphan branch',
        'updatedAt': 600,
        'origin': {'threadId': 't_deleted', 'messageId': 'm99'},
      },
    ]);
    expect(orphanTree.isOriginMissing('t_orphan', const {}), isTrue);
    expect(tree.search('Cost').map((n) => n.threadId), ['t1']);
  });

  testWidgets('MozeBranchIndicatorChip and MozeBranchTreeSheet render & navigate',
      (tester) async {
    final tree = MozeBranchTree.build([
      {'threadId': 't0', 'title': 'Root chat', 'updatedAt': 100},
      {
        'threadId': 't1',
        'title': 'Plan B',
        'updatedAt': 200,
        'origin': {'threadId': 't0', 'messageId': 'm1'},
      },
    ]);
    MozeBranchNode? selected;

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Column(
          children: [
            MozeBranchIndicatorChip(
              branches: tree.branchesAtMessage('t0', 'm1'),
              onSelectBranch: (n) => selected = n,
              onCreateBranch: () {},
            ),
            Expanded(
              child: MozeBranchTreeSheet(
                embedded: true,
                tree: tree,
                currentThreadId: 't0',
                visibleMessageIds: const {'m1'},
                onSelectThread: (n) => selected = n,
              ),
            ),
          ],
        ),
      ),
    ));

    expect(find.text('1 branch'), findsOneWidget);
    expect(find.text('Plan B'), findsOneWidget);
    await tester.tap(find.text('Plan B'));
    await tester.pump();
    expect(selected?.threadId, 't1');
  });
}
