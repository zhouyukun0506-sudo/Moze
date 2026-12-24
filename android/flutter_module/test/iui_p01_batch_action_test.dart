import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:openmausbot_flutter/features/actions/host_action_journal.dart';
import 'package:openmausbot_flutter/features/iui/iui_batch_action.dart';

import 'support/simulated_batch_host.dart';

void main() {
  late Directory tempRoot;
  late SimulatedDiskState disk;

  String newWorkspace(String name) {
    final dir = Directory('${tempRoot.path}/$name');
    dir.createSync(recursive: true);
    Directory('${dir.path}/inbox').createSync(recursive: true);
    Directory('${dir.path}/out').createSync(recursive: true);
    return dir.path;
  }

  String writeWs(String root, String rel, String content) {
    final f = File('$root/$rel');
    f.parent.createSync(recursive: true);
    f.writeAsStringSync(content, flush: true);
    return f.path;
  }

  setUp(() {
    tempRoot = Directory.systemTemp.createTempSync('moze-p01-dart-');
  });

  tearDown(() {
    if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
  });

  Future<(IuiBatchEnvironment, HostActionJournal, SimulatedBatchHost)> setupJournal(
    String rootPath, {
    String contextKey = 'chat|msg-1|0',
    HostActionJournal Function(IuiBatchFileAdapter adapter, String storageKey)? customBuilder,
  }) async {
    final host = SimulatedBatchHost(disk);
    final env = await IuiBatchEnvironment.load(host);
    final storageKey = batchJournalStorageKey(contextKey);
    final adapter = IuiBatchFileAdapter(host: host, environment: env);
    final journal = customBuilder?.call(adapter, storageKey) ??
        HostActionJournal(
          storageKey: storageKey,
          store: HostWidgetStateStore(host),
          actionIdBuilder: (p, s, m) => fileBatchActionId(storageKey, p, s, m),
          adapter: adapter,
        );
    await journal.restore();
    return (env, journal, host);
  }

  HostActionItem itemFor(
    String id,
    String path,
    int size,
    int modified, {
    String op = 'move',
    String? dir,
    bool selected = true,
  }) {
    return HostActionItem(
      id: id,
      sourcePath: path,
      label: path.split('/').last,
      expectedSize: size,
      expectedModified: modified,
      operation: op,
      directory: op == 'trash' ? null : dir,
      selected: selected,
    );
  }

  HostActionItem liveItem(String root, String id, String rel, String wsRoot,
      {String op = 'move', String? targetDir, bool selected = true}) {
    final f = File('$wsRoot/$rel');
    final st = f.statSync();
    return itemFor(id, f.path, st.size, st.modified.millisecondsSinceEpoch,
        op: op,
        dir: op == 'trash' ? null : (targetDir ?? '$wsRoot/out'),
        selected: selected);
  }

  test('selection A,C vs A,B with equal counts touches different exact files', () async {
    for (final choice in [
      ('row-A', 'inbox/A.txt', 'row-C', 'inbox/C.txt'),
      ('row-A', 'inbox/A.txt', 'row-B', 'inbox/B.txt'),
    ]) {
      final wsRoot = newWorkspace('sel-${choice.$2}-${choice.$4}');
      disk = SimulatedDiskState(Directory(wsRoot));
      final contents = {
        'A.txt': 'content-A-${wsRoot.hashCode}',
        'B.txt': 'content-B-${wsRoot.hashCode}',
        'C.txt': 'content-C-${wsRoot.hashCode}',
      };
      for (final e in contents.entries) {
        writeWs(wsRoot, 'inbox/${e.key}', e.value);
      }
      final (env, journal, _) = await setupJournal(wsRoot);
      expect(env.supported, isTrue);
      final chosen = [
        liveItem(wsRoot, choice.$1, choice.$2, wsRoot),
        liveItem(wsRoot, choice.$3, choice.$4, wsRoot),
      ];
      journal.setItemsIfIdle([
        for (final rel in ['inbox/A.txt', 'inbox/B.txt', 'inbox/C.txt'])
          liveItem(wsRoot, 'row-${rel.substring(6, 7)}', rel, wsRoot,
              selected: chosen.any((c) => c.sourcePath.endsWith(rel))),
      ]);
      final summary = await journal.confirmAndRun(chosen);
      expect(summary.message, isNotEmpty);
      for (final entry in contents.entries) {
        final src = File('$wsRoot/inbox/${entry.key}');
        final moved = File('$wsRoot/out/${entry.key}');
        final selected = entry.key == choice.$2.split('/').last ||
            entry.key == choice.$4.split('/').last;
        if (selected) {
          expect(src.existsSync(), isFalse, reason: '${entry.key} should move');
          expect(moved.readAsStringSync(), entry.value);
          expect(journal.items.firstWhere((i) => i.label == entry.key).status,
              HostItemStatus.completed);
          expect(journal.items.firstWhere((i) => i.label == entry.key).receipt?['executionCount'], 1);
        } else {
          expect(src.readAsStringSync(), entry.value, reason: '${entry.key} unselected must stay');
          expect(moved.existsSync(), isFalse);
          expect(journal.items.firstWhere((i) => i.label == entry.key).status,
              isNot(HostItemStatus.completed));
        }
      }
      expect(journal.items.every((i) => (i.receipt?['executionCount'] as num? ?? 1) == 1), isTrue);
    }
  });

  test('version conflict on C pauses C only, re-confirm C does C alone with new version', () async {
    final wsRoot = newWorkspace('conflict');
    disk = SimulatedDiskState(Directory(wsRoot));
    writeWs(wsRoot, 'inbox/A.txt', 'alpha-v1');
    writeWs(wsRoot, 'inbox/B.txt', 'bravo-v1');
    writeWs(wsRoot, 'inbox/C.txt', 'charlie-v1');
    final bModBefore = File('$wsRoot/inbox/B.txt').statSync().modified.millisecondsSinceEpoch;

    final host = SimulatedBatchHost(disk);
    final env = await IuiBatchEnvironment.load(host);
    final adapter = IuiBatchFileAdapter(host: host, environment: env);
    final storageKey = batchJournalStorageKey('conflict-test');
    final journal = HostActionJournal(
      storageKey: storageKey,
      store: HostWidgetStateStore(host),
      actionIdBuilder: (p, s, m) => fileBatchActionId(storageKey, p, s, m),
      adapter: adapter,
    );
    journal.setItemsIfIdle([
      liveItem(wsRoot, 'row-A', 'inbox/A.txt', wsRoot),
      liveItem(wsRoot, 'row-B', 'inbox/B.txt', wsRoot, selected: false),
      liveItem(wsRoot, 'row-C', 'inbox/C.txt', wsRoot),
    ]);
    // Modify C after confirmation on A and right before C executes.
    disk.onAfterMutate = (op, sourcePath) {
      if (sourcePath.endsWith('inbox/A.txt')) {
        File('$wsRoot/inbox/C.txt').writeAsStringSync('charlie-v2-edited', flush: true);
      }
    };
    final cBefore = journal.items.firstWhere((i) => i.id == 'row-C');
    final chosen = [
      journal.items.firstWhere((i) => i.id == 'row-A'),
      liveItem(wsRoot, 'row-C', 'inbox/C.txt', wsRoot),
    ];
    await journal.confirmAndRun(chosen);
    final aAfter1 = journal.items.firstWhere((i) => i.id == 'row-A');
    final cAfter1 = journal.items.firstWhere((i) => i.id == 'row-C');
    expect(aAfter1.status, HostItemStatus.completed);
    expect(cAfter1.status, HostItemStatus.conflict);
    expect(cAfter1.errorCode, 'file_version_conflict');
    expect(cAfter1.message, contains('版本冲突'));
    expect(File('$wsRoot/inbox/C.txt').readAsStringSync(), 'charlie-v2-edited');
    expect(File('$wsRoot/out/C.txt').existsSync(), isFalse);
    expect(File('$wsRoot/inbox/B.txt').readAsStringSync(), 'bravo-v1');
    expect(bModBefore, File('$wsRoot/inbox/B.txt').statSync().modified.millisecondsSinceEpoch);

    // Re-confirm only C (A is completed and cannot be re-selected/executed).
    final cReconfirm = liveItem(wsRoot, 'row-C', 'inbox/C.txt', wsRoot);
    expect(cReconfirm.actionId, isEmpty); // actionId built by journal from version
    await journal.confirmAndRun([cReconfirm]);
    final aAfter2 = journal.items.firstWhere((i) => i.id == 'row-A');
    final cAfter2 = journal.items.firstWhere((i) => i.id == 'row-C');
    expect(cAfter2.status, HostItemStatus.completed);
    expect(cAfter2.sourcePath, cBefore.sourcePath);
    expect(aAfter2.receipt?['actionId'], aAfter1.receipt?['actionId']);
    expect(File('$wsRoot/out/A.txt').existsSync(), isTrue);
    expect(File('$wsRoot/out/A (1).txt').existsSync(), isFalse);
    expect(File('$wsRoot/out/A.txt').readAsStringSync(), 'alpha-v1');
    expect(File('$wsRoot/out/C.txt').readAsStringSync(), 'charlie-v2-edited');
    expect(File('$wsRoot/inbox/B.txt').readAsStringSync(), 'bravo-v1');
    expect(cAfter2.receipt?['executionCount'], 1);
    expect(cAfter1.actionId.isNotEmpty && cAfter2.actionId != cAfter1.actionId, isTrue);
  });

  test('receipt lost after write reconciles to completed without re-write, and survives restart', () async {
    final wsRoot = newWorkspace('receipt-loss');
    disk = SimulatedDiskState(Directory(wsRoot));
    writeWs(wsRoot, 'inbox/A.txt', 'alpha-durable');
    disk.dropNextMutateReceipt = true;
    final (_, journal, host) = await setupJournal(wsRoot);
    final item = liveItem(wsRoot, 'row-A', 'inbox/A.txt', wsRoot);
    journal.setItemsIfIdle([item]);
    await journal.confirmAndRun([item]);
    final done = journal.items.single;
    expect(done.status, HostItemStatus.completed);
    expect(done.message, contains('回读核实'));
    expect(disk.mutateCalls, 1);
    expect(File('$wsRoot/out/A.txt').readAsStringSync(), 'alpha-durable');
    expect(File('$wsRoot/inbox/A.txt').existsSync(), isFalse);

    // Simulate restart: new disk-host bridge instance + fresh journal, persisted status forced to running.
    final storageKey = journal.storageKey;
    final saved = disk.widgetState[storageKey]!;
    final itemsList = (saved['items'] as List).cast<Map<String, Object?>>();
    itemsList.first['status'] = 'running';
    final host2 = SimulatedBatchHost(disk);
    final env2 = await IuiBatchEnvironment.load(host2);
    final adapter2 = IuiBatchFileAdapter(host: host2, environment: env2);
    final restarted = HostActionJournal(
      storageKey: storageKey,
      store: HostWidgetStateStore(host2),
      actionIdBuilder: (p, s, m) => fileBatchActionId(storageKey, p, s, m),
      adapter: adapter2,
    );
    await restarted.restore();
    expect(restarted.items.single.status, HostItemStatus.unverified);
    await restarted.reconcileUnverified();
    expect(restarted.items.single.status, HostItemStatus.completed);
    expect(disk.mutateCalls, 1, reason: 'restart reconcile must never re-invoke write');
    expect(disk.physicalWrites.values.single, 1);
    expect(disk.reconcileCalls, greaterThan(0));
  });

  test('crash after publish with intent credential is recovered and anchored after restart without rewrite', () async {
    final wsRoot = newWorkspace('crash-no-ledger');
    disk = SimulatedDiskState(Directory(wsRoot));
    writeWs(wsRoot, 'inbox/A.txt', 'crash-content');
    final host = SimulatedBatchHost(disk);
    final storageKey = batchJournalStorageKey('crash-key');
    final adapter = IuiBatchFileAdapter(
        host: host, environment: await IuiBatchEnvironment.load(host));
    final journal = HostActionJournal(
      storageKey: storageKey,
      store: HostWidgetStateStore(host),
      actionIdBuilder: (p, s, m) => fileBatchActionId(storageKey, p, s, m),
      adapter: adapter,
    );
    final item = liveItem(wsRoot, 'row-A', 'inbox/A.txt', wsRoot);
    journal.setItemsIfIdle([item]);
    // Force host commit to land with pre-execution intent credential while journal stays
    // 'running' and no commit receipt is recorded (process killed before receipt write).
    final src = File('$wsRoot/inbox/A.txt');
    final size = src.lengthSync(), mtime = src.statSync().modified.millisecondsSinceEpoch;
    await host.simulateCrashAfterPublishWithIntent({
      'workspaceRoot': wsRoot,
      'operation': 'move',
      'path': src.path,
      'directory': '$wsRoot/out',
      'expectedSize': size,
      'expectedModified': mtime,
      'actionId': 'ab-crash-sim',
    });
    journal.items[0] = item.copyWith(status: HostItemStatus.running, actionId: 'ab-crash-sim');
    // Persist running journal entry to store.
    await HostWidgetStateStore(host).save(storageKey, {
      'version': 1,
      'items': [journal.items[0].copyWith(actionId: 'ab-crash-sim').toJson()],
    });
    final host2 = SimulatedBatchHost(disk);
    final adapter2 = IuiBatchFileAdapter(
        host: host2, environment: await IuiBatchEnvironment.load(host2));
    final restarted = HostActionJournal(
      storageKey: storageKey,
      store: HostWidgetStateStore(host2),
      actionIdBuilder: (p, s, m) => fileBatchActionId(storageKey, p, s, m),
      adapter: adapter2,
    );
    await restarted.restore();
    expect(restarted.items.single.status, HostItemStatus.unverified);
    await restarted.reconcileUnverified();
    expect(restarted.items.single.status, HostItemStatus.completed);
    expect(disk.mutateCalls, 0, reason: 'pure reconcile never writes');
    expect(size, greaterThan(0));
    expect(File('$wsRoot/out/A.txt').readAsStringSync(), 'crash-content');
  });

  test('unverifiable state stays unverified and never auto-writes', () async {
    final wsRoot = newWorkspace('ambiguous');
    disk = SimulatedDiskState(Directory(wsRoot));
    writeWs(wsRoot, 'out/A.txt', 'same-body');
    writeWs(wsRoot, 'out/A (1).txt', 'same-body');
    final f1 = File('$wsRoot/out/A.txt');
    final f2 = File('$wsRoot/out/A (1).txt');
    final fixed = DateTime.fromMillisecondsSinceEpoch(1700000000123);
    f1.setLastModifiedSync(fixed);
    f2.setLastModifiedSync(fixed);
    final storageKey = batchJournalStorageKey('ambig-key');
    await SimulatedDiskState.storeSeed(disk, storageKey, itemFor('row-A', '$wsRoot/inbox/A.txt', 9, fixed.millisecondsSinceEpoch, op: 'move').toJson());
    // Replace with unverified persisted status:
    final seedItems = ((disk.widgetState[storageKey]!)['items'] as List).cast<Map<String, Object?>>();
    seedItems.first['status'] = 'unverified';
    seedItems.first['actionId'] = 'ab-ambig-1';
    final (_, journal, _) = await setupJournal(wsRoot, contextKey: 'ambig-key');
    expect(journal.items.single.status, HostItemStatus.unverified);
    await journal.reconcileUnverified();
    expect(journal.items.single.status, HostItemStatus.unverified);
    expect(journal.items.single.status, isNot(HostItemStatus.completed));
    expect(disk.mutateCalls, 0);
  });

  test('double-submit confirmAndRun runs one batch and physical writes once per file', () async {
    final wsRoot = newWorkspace('double-tap');
    disk = SimulatedDiskState(Directory(wsRoot));
    writeWs(wsRoot, 'inbox/A.txt', 'alpha');
    writeWs(wsRoot, 'inbox/C.txt', 'charlie');
    final (_, journal, _) = await setupJournal(wsRoot);
    final items = [
      liveItem(wsRoot, 'row-A', 'inbox/A.txt', wsRoot),
      liveItem(wsRoot, 'row-C', 'inbox/C.txt', wsRoot),
    ];
    journal.setItemsIfIdle(items);
    await Future.wait([
      journal.confirmAndRun(items),
      journal.confirmAndRun(items),
      journal.confirmAndRun(items),
    ]);
    expect(disk.mutateCalls, 2);
    expect(disk.physicalWrites.values.toList(), [1, 1]);
    expect(journal.items.every((i) => i.status == HostItemStatus.completed), isTrue);
  });

  test('user cancel stops remaining queued items without touching their files or undoing done ones', () async {
    final wsRoot = newWorkspace('cancel');
    disk = SimulatedDiskState(Directory(wsRoot));
    writeWs(wsRoot, 'inbox/A.txt', 'alpha');
    writeWs(wsRoot, 'inbox/B.txt', 'bravo');
    writeWs(wsRoot, 'inbox/C.txt', 'charlie');
    late HostActionJournal journal;
    disk.onAfterMutate = (op, path) {
      if (path.endsWith('A.txt')) journal.requestCancel();
    };
    final (_, j, _) = await setupJournal(wsRoot);
    journal = j;
    final items = [
      liveItem(wsRoot, 'row-A', 'inbox/A.txt', wsRoot),
      liveItem(wsRoot, 'row-B', 'inbox/B.txt', wsRoot),
      liveItem(wsRoot, 'row-C', 'inbox/C.txt', wsRoot),
    ];
    journal.setItemsIfIdle(items);
    await journal.confirmAndRun(items);
    final byId = {for (final e in journal.items) e.id: e};
    expect(byId['row-A']!.status, HostItemStatus.completed);
    expect(byId['row-B']!.status, HostItemStatus.cancelled);
    expect(byId['row-C']!.status, HostItemStatus.cancelled);
    expect(File('$wsRoot/inbox/B.txt').readAsStringSync(), 'bravo');
    expect(File('$wsRoot/inbox/C.txt').readAsStringSync(), 'charlie');
    expect(journal.lastBatchMessage, contains('已取消'));
  });

  test('workspace switch and permission revoke mid-batch stop writes and never touch new workspace', () async {
    final wsRoot = newWorkspace('ws-before');
    final otherRoot = newWorkspace('ws-after');
    writeWs(otherRoot, 'inbox/A.txt', 'other-workspace-file');
    disk = SimulatedDiskState(Directory(wsRoot));
    writeWs(wsRoot, 'inbox/A.txt', 'alpha');
    writeWs(wsRoot, 'inbox/C.txt', 'charlie');
    late HostActionJournal journal;
    disk.onAfterMutate = (op, path) {
      // Switch workspace AND revoke local scope after A.
      disk.rootDir = Directory(otherRoot);
      disk.epoch = 99;
    };
    final (env, j, host) = await setupJournal(wsRoot);
    journal = j;
    final adapter = journal.adapter! as IuiBatchFileAdapter;
    adapter.environment = env;
    final items = [
      liveItem(wsRoot, 'row-A', 'inbox/A.txt', wsRoot),
      liveItem(wsRoot, 'row-C', 'inbox/C.txt', wsRoot),
    ];
    journal.setItemsIfIdle(items);
    await journal.confirmAndRun(items);
    expect(journal.items.last.status, isNot(HostItemStatus.completed));
    expect(File('$wsRoot/inbox/C.txt').readAsStringSync(), 'charlie');
    expect(File('$otherRoot/inbox/A.txt').readAsStringSync(), 'other-workspace-file');
    expect(File('$otherRoot/out/A.txt').existsSync(), isFalse);
    expect(journal.lastBatchMessage, isNotEmpty);

    // Offline remote Mac target -> environment degrades to preview-only.
    final offlineDisk = SimulatedDiskState(Directory(wsRoot))
      ..mode = 'mac'
      ..workspaceId = 'mac-remote';
    final remoteEnv = await IuiBatchEnvironment.load(SimulatedBatchHost(offlineDisk));
    expect(remoteEnv.supported, isFalse);
    expect(remoteEnv.reason, contains('降级'));

    // Old native client lacking actionLedger -> degrades cleanly, zero writes.
    final oldDisk = SimulatedDiskState(Directory(wsRoot))..supportsLedger = false;
    final oldHost = SimulatedBatchHost(oldDisk);
    final oldEnv = await IuiBatchEnvironment.load(oldHost);
    expect(oldEnv.supported, isFalse);
    expect(oldEnv.reason, contains('不支持'));
    expect(oldEnv.reason, contains('降级'));
    expect(oldDisk.mutateCalls, 0);
  });

  test('undo is distinct from completed, refuses when target modified after completion, and skips store failures', () async {
    final wsRoot = newWorkspace('undo');
    disk = SimulatedDiskState(Directory(wsRoot));
    writeWs(wsRoot, 'inbox/A.txt', 'alpha-content');
    writeWs(wsRoot, 'inbox/B.txt', 'bravo-content');
    final (_, journal, _) = await setupJournal(wsRoot);
    final a = liveItem(wsRoot, 'row-A', 'inbox/A.txt', wsRoot);
    final b = liveItem(wsRoot, 'row-B', 'inbox/B.txt', wsRoot);
    journal.setItemsIfIdle([a, b]);
    await journal.confirmAndRun([a, b]);
    expect(journal.items.every((i) => i.status == HostItemStatus.completed), isTrue);

    // B was edited externally after completion -> undo must be refused and stay completed.
    File('$wsRoot/out/B.txt').writeAsStringSync('bravo-edited-later-bigger', flush: true);
    final undoneCount = await journal.undoCompleted({'row-A', 'row-B'});
    expect(undoneCount, 1);
    final afterA = journal.items.firstWhere((i) => i.id == 'row-A');
    final afterB = journal.items.firstWhere((i) => i.id == 'row-B');
    expect(afterA.status, HostItemStatus.undone);
    expect(afterB.status, HostItemStatus.completed);
    expect(File('$wsRoot/inbox/A.txt').readAsStringSync(), 'alpha-content');
    expect(File('$wsRoot/out/A.txt').existsSync(), isFalse);
    expect(File('$wsRoot/out/B.txt').readAsStringSync(), 'bravo-edited-later-bigger');

    // Journal save failure prevents any native write from starting.
    final wsRoot2 = newWorkspace('savefail');
    disk = SimulatedDiskState(Directory(wsRoot2))..failSaves = true;
    writeWs(wsRoot2, 'inbox/A.txt', 'alpha2');
    final (_, journal2, _) = await setupJournal(wsRoot2);
    final item2 = liveItem(wsRoot2, 'row-A', 'inbox/A.txt', wsRoot2);
    journal2.setItemsIfIdle([item2]);
    await journal2.confirmAndRun([item2]);
    expect(disk.mutateCalls, 0);
    expect(File('$wsRoot2/inbox/A.txt').readAsStringSync(), 'alpha2');
    expect(journal2.lastBatchMessage, contains('台账'));
  });
}
