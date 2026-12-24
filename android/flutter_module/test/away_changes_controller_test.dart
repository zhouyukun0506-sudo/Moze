import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmausbot_flutter/features/chat/away_changes_controller.dart';
import 'package:openmausbot_flutter/features/v081/delta_models_801.dart';

Map<String, Object?> row(String id, {int at = 1, String text = 'reply', bool failed = false, bool decision = false}) {
  return <String, Object?>{
    'id': id,
    'role': 'assistant',
    'kind': 'text',
    if (decision) 'requestPending': true,
    if (failed) 'turnSucceeded': false,
    'text': text,
    'at': at,
  };
}

void main() {
  test('controller source stays under 800 lines', () {
    final lines = File('lib/features/chat/away_changes_controller.dart')
        .readAsLinesSync();
    expect(lines.length, lessThan(800));
  });

  test('first sight baselines history; fresh SSE rows surface and markRead persists', () async {
    final persisted = <String, Map<String, Object?>>{};
    Future<Map<String, Object?>?> read(String k) async => persisted[k];
    Future<void> write(String k, Map<String, Object?> v) async {
      persisted[k] = Map<String, Object?>.from(v);
    }

    final ledger = AwayChangesLedger(readState: read, writeState: write);
    final c = AwayChangesController(ledger: ledger);
    addTearDown(c.dispose);

    final history = <Map<String, Object?>>[
      row('m1', at: 10, text: 'old reply'),
      row('m2', at: 11, text: 'second old'),
      <String, Object?>{'id': 'u1', 'role': 'user', 'text': 'question', 'at': 12},
    ];
    await c.restore();
    c.recompute(threadId: 't1', messages: history, freshMessageIds: {'m1', 'm2'});
    expect(c.summary, isNotNull);
    expect(c.summary!.isEmpty, isTrue, reason: 'history is baseline, not unread');

    // Foreground recompute must never advance read cursor.
    final live = <Map<String, Object?>>[
      ...history,
      row('m3', at: 20, text: 'new   reply\nline'),
    ];
    c.recompute(threadId: 't1', messages: live, freshMessageIds: {'m3'});
    expect(c.summary!.entries.map((e) => e.messageId), ['m3']);
    expect(c.summary!.entries.single.label, 'new reply line');

    // Still unread after another recompute without freshIds (foreground switch).
    c.recompute(threadId: 't1', messages: live);
    expect(c.summary!.entries.map((e) => e.messageId), ['m3']);

    // Older paged-in history is not misclassified as a new reply.
    c.recompute(threadId: 't1', messages: [row('m0', at: 5, text: 'older page'), ...live]);
    expect(c.summary!.entries.map((e) => e.messageId), ['m3']);

    await c.markReadUpTo('t1', c.summary!.maxLiveCursor);
    expect(c.summary!.isEmpty, isTrue);
    expect(persisted[AwayChangesLedger.storageKey]?['schemaVersion'], 2);

    // New controller + ledger restore from disk -> cursor preserved.
    final c2 = AwayChangesController(
      ledger: AwayChangesLedger(readState: read, writeState: write),
    );
    addTearDown(c2.dispose);
    await c2.restore();
    c2.recompute(threadId: 't1', messages: live);
    expect(c2.summary!.isEmpty, isTrue, reason: 'restored read cursor suppresses m3');

    c2.recompute(threadId: 't1', messages: [...live, row('m4', at: 30)], freshMessageIds: {'m4'});
    expect(c2.summary!.entries.map((e) => e.messageId), ['m4']);
    await c2.markAllRead();
    expect(c2.summary!.isEmpty, isTrue);
  });

  test('classifies failed and decision entries and captures initial anchor once', () {
    final c = AwayChangesController(
      ledger: AwayChangesLedger(),
      isThreadRevoked: (tid) => tid == 'revoked',
    );
    addTearDown(c.dispose);
    c.recompute(threadId: 't1', messages: const []);
    c.captureInitialAnchor('first-anchor');
    c.captureInitialAnchor('second-anchor');
    expect(c.initialAnchorId, 'first-anchor');

    final base = <Map<String, Object?>>[row('m1', at: 10)];
    c.recompute(threadId: 't1', messages: base);
    c.recompute(
      threadId: 't1',
      messages: [
        ...base,
        row('m2', at: 11, failed: true, text: 'boom'),
        row('m3', at: 12, decision: true, text: 'approve?'),
      ],
      freshMessageIds: {'m2', 'm3'},
    );
    expect(c.summary!.failedCount, 1);
    expect(c.summary!.decisionCount, 1);

    c.recompute(threadId: 'revoked', messages: base, isRevoked: (t) => t == 'revoked');
    expect(c.summary, isNull);
  });

  test('purgeThread clears summary and re-baselines without stale unread; notify:false is silent', () {
    var writes = 0;
    final ledger = AwayChangesLedger(
      readState: (k) async => null,
      writeState: (k, v) async => writes++,
    );
    final c = AwayChangesController(ledger: ledger);
    addTearDown(c.dispose);
    var notifications = 0;
    c.addListener(() => notifications++);

    c.recompute(threadId: 't1', messages: [row('m1', at: 1)], notify: false);
    expect(notifications, 0);
    expect(c.summary!.isEmpty, isTrue);

    c.recompute(threadId: 't1', messages: [row('m1', at: 1), row('m2', at: 2)], freshMessageIds: {'m2'});
    expect(notifications, 1);
    expect(c.summary!.entries.length, 1);

    // Identical recompute does not emit redundant notifications.
    c.recompute(threadId: 't1', messages: [row('m1', at: 1), row('m2', at: 2)], freshMessageIds: {'m2'});
    expect(notifications, 1);

    c.purgeThread('t1', notify: false);
    expect(c.summary, isNull);
    c.recompute(threadId: 't1', messages: [row('m1', at: 1), row('m2', at: 2)], notify: false);
    expect(c.summary!.isEmpty, isTrue, reason: 'purged thread re-baselines current rows');
    Future<void>.delayed(Duration.zero).then((_) => expect(writes, greaterThanOrEqualTo(0)));
  });

  testWidgets('AwayChangesScope injects controller via InheritedWidget and rebuilds on notify',
      (tester) async {
    final ledger = AwayChangesLedger();
    final c = AwayChangesController(ledger: ledger);
    addTearDown(c.dispose);
    var builds = 0;

    Widget reader(BuildContext context) {
      final ctrl = AwayChangesScope.of(context);
      ctrl.summary?.entries.length; // touch
      return Text('count:${ctrl.summary?.entries.length ?? 0}');
    }

    await tester.pumpWidget(MaterialApp(
      home: AwayChangesScope(
        controller: c,
        child: Builder(builder: (context) {
          builds++;
          return reader(context);
        }),
      ),
    ));
    expect(find.text('count:0'), findsOneWidget);

    final before = builds;
    c.recompute(threadId: 't1', messages: [row('m1', at: 1)]);
    c.recompute(threadId: 't1', messages: [row('m1', at: 1), row('m2', at: 2)], freshMessageIds: {'m2'});
    await tester.pump();
    expect(builds, greaterThan(before));
    expect(find.text('count:1'), findsOneWidget);
  });
}
