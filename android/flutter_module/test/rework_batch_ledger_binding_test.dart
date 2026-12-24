import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmausbot_flutter/features/actions/host_action_journal.dart';
import 'package:openmausbot_flutter/features/iui/iui_batch_action.dart';

import 'support/simulated_batch_host.dart';

void main() {
  test('fileBatchActionId binds operation, workspace, source content version, target and confirmation scope', () {
    final base = fileBatchActionId('scope', '/ws/a.txt', 4, 100,
        operation: 'move', directory: '/ws/out', workspaceRoot: '/ws', expectedSha256: 's1', confirmationScope: 'c1');
    expect(fileBatchActionId('scope', '/ws/a.txt', 4, 100, operation: 'copy', directory: '/ws/out', workspaceRoot: '/ws', expectedSha256: 's1', confirmationScope: 'c1'), isNot(base));
    expect(fileBatchActionId('scope', '/ws/a.txt', 4, 100, operation: 'move', directory: '/ws/other', workspaceRoot: '/ws', expectedSha256: 's1', confirmationScope: 'c1'), isNot(base));
    expect(fileBatchActionId('scope', '/ws/a.txt', 4, 100, operation: 'move', directory: '/ws/out', workspaceRoot: '/ws2', expectedSha256: 's1', confirmationScope: 'c1'), isNot(base));
    expect(fileBatchActionId('scope', '/ws/a.txt', 4, 100, operation: 'move', directory: '/ws/out', workspaceRoot: '/ws', expectedSha256: 's2', confirmationScope: 'c1'), isNot(base));
    expect(fileBatchActionId('scope', '/ws/a.txt', 4, 100, operation: 'move', directory: '/ws/out', workspaceRoot: '/ws', expectedSha256: 's1', confirmationScope: 'c2'), isNot(base));
  });

  test('no-credential manual move stays unverified through journal restart and cannot be undone or retried', () async {
    final temp = Directory.systemTemp.createTempSync('moze-nocred-dart-');
    addTearDown(() => temp.deleteSync(recursive: true));
    final root = Directory('${temp.path}/ws')..createSync();
    Directory('${root.path}/inbox').createSync();
    Directory('${root.path}/out').createSync();
    final disk = SimulatedDiskState(root);
    final host = SimulatedBatchHost(disk);
    final env = await IuiBatchEnvironment.load(host);
    final storageKey = batchJournalStorageKey('nocred-ctx');
    final journal = HostActionJournal(
      storageKey: storageKey,
      store: HostWidgetStateStore(host),
      actionIdBuilder: (p, s, m) => fileBatchActionId(storageKey, p, s, m),
      adapter: IuiBatchFileAdapter(host: host, environment: env),
    );
    final src = File('${root.path}/inbox/A.txt')..writeAsStringSync('secret-body');
    final st = src.statSync();
    // Unsubmitted OS-level rename to lookalike destination, journal thinks it was running.
    src.renameSync('${root.path}/out/A.txt');
    await SimulatedDiskState.storeSeed(disk, storageKey, HostActionItem(
      id: 'row-A', sourcePath: '${root.path}/inbox/A.txt', label: 'A.txt',
      expectedSize: st.size, expectedModified: st.modified.millisecondsSinceEpoch,
      operation: 'move', directory: '${root.path}/out', actionId: 'ab-nocred-j1',
      status: HostItemStatus.running,
    ).toJson());

    final host2 = SimulatedBatchHost(disk);
    final restarted = HostActionJournal(
      storageKey: storageKey,
      store: HostWidgetStateStore(host2),
      actionIdBuilder: (p, s, m) => fileBatchActionId(storageKey, p, s, m),
      adapter: IuiBatchFileAdapter(host: host2, environment: await IuiBatchEnvironment.load(host2)),
    );
    await restarted.restore();
    await restarted.reconcileUnverified();
    expect(restarted.items.single.status, HostItemStatus.unverified);
    final undone = await restarted.undoCompleted({'row-A'});
    expect(undone, 0, reason: 'suspicious unverified object must never be auto-undone');
    expect(File('${root.path}/out/A.txt').readAsStringSync(), 'secret-body');
    expect(disk.mutateCalls, 0);
  });
}
