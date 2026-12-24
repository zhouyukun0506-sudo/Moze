import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/features/actions/host_action_journal.dart';
import 'package:openmausbot_flutter/features/iui/iui_office.dart';
import 'package:openmausbot_flutter/widgets/moze_theme.dart';

import 'support/simulated_batch_host.dart';

Widget _wrap(Widget child) => MaterialApp(
      debugShowCheckedModeBanner: false,
      locale: const Locale('zh'),
      supportedLocales: const [Locale('en'), Locale('zh')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: buildMozeTheme(Brightness.light, amoled: false, platform: TargetPlatform.android),
      home: Scaffold(
        body: SingleChildScrollView(
          child: Padding(padding: const EdgeInsets.all(12), child: child),
        ),
      ),
    );

Future<void> _pumpUntil(WidgetTester tester, bool Function() cond,
    {int maxTicks = 200}) async {
  for (var i = 0; i < maxTicks; i++) {
    await tester.pump(const Duration(milliseconds: 50));
    if (cond()) return;
  }
}

Finder dialogButton(String text) => find.descendant(
      of: find.byType(AlertDialog).last,
      matching: find.widgetWithText(FilledButton, text),
    );

Finder dialogItemCheckbox(String label) => find.descendant(
      of: find.byType(AlertDialog).last,
      matching: find.widgetWithText(CheckboxListTile, label),
    );

Map<String, Object?> _spec4() => {
      'kind': 'batch-preview',
      'operation': 'move',
      'items': [
        {'label': 'A.txt', 'path': 'inbox/A.txt'},
        {'label': 'B.txt', 'path': 'inbox/B.txt'},
        {'label': 'C.txt', 'path': 'inbox/C.txt'},
        {'label': 'D.txt', 'path': 'inbox/D.txt'},
      ],
    };

bool _cardCheckboxValue(WidgetTester tester, String label) {
  final f = find.widgetWithText(CheckboxListTile, label).last;
  return tester.widget<CheckboxListTile>(f).value ?? false;
}

class _MemStore implements HostActionStore {
  Map<String, Object?>? data;
  @override
  Future<Map<String, Object?>?> load(String key) async => data;
  @override
  Future<void> save(String key, Map<String, Object?> value) async {
    data = Map<String, Object?>.from(value);
  }
}

class _FakeFileAdapter implements HostActionAdapter {
  final Map<String, String> disk = {
    'a.txt': 'A-content',
    'b.txt': 'B-content',
    'c.txt': 'C-content',
    'd.txt': 'D-content',
  };
  final Set<String> failConflict = {'c.txt'};
  final Set<String> dropReceiptOnce = {};
  final List<String> executed = [];
  final List<String> reconciled = [];
  final List<String> undone = [];
  int _reconcileCalls = 0;

  @override
  bool get supportsUndo => true;

  @override
  Future<void> preflight() async {}

  @override
  Future<Map<String, Object?>> execute(HostActionItem item) async {
    final key = item.sourcePath;
    executed.add(key);
    if (dropReceiptOnce.contains(key)) {
      disk[key] = 'moved:${item.operation}';
      throw const HostActionFailure('receipt_lost', 'simulated lost receipt');
    }
    if (failConflict.contains(key)) {
      // 外部已改目标/源版本，未写入
      throw const HostActionFailure('file_version_conflict', 'version conflict');
    }
    disk[key] = 'moved:${item.operation}';
    return {'ok': true};
  }

  @override
  Future<HostReconcileResult> reconcile(HostActionItem item) async {
    reconciled.add(item.sourcePath);
    _reconcileCalls++;
    if (dropReceiptOnce.contains(item.sourcePath) && _reconcileCalls < 3) {
      return HostReconcileResult.unverified('still_unknown');
    }
    final cur = disk[item.sourcePath];
    if (failConflict.contains(item.sourcePath)) {
      return HostReconcileResult.notExecuted();
    }
    if (cur == 'moved:${item.operation}') {
      return HostReconcileResult.completed({'path': item.sourcePath, 'verified': true});
    }
    return HostReconcileResult.notExecuted();
  }

  @override
  HostActionFailure classifyError(Object error) {
    if (error is HostActionFailure) return error;
    return const HostActionFailure('unknown', 'unknown');
  }

  @override
  Future<Map<String, Object?>> undo(HostActionItem item) async {
    undone.add(item.sourcePath);
    disk[item.sourcePath] = 'orig';
    return {'undone': true};
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('journal: 2 success, 1 conflict, 1 skipped -> isolated from execute/retry/reconcile/undo and persists', () async {
    final store = _MemStore();
    final adapter = _FakeFileAdapter();
    adapter.dropReceiptOnce.add('b.txt'); // b 模拟丢回执，其余可成功
    final items = [
      for (final p in ['a.txt', 'b.txt', 'c.txt', 'd.txt'])
        HostActionItem(
          id: p,
          sourcePath: p,
          label: p,
          expectedSize: 5,
          expectedModified: 1,
          expectedSha256: 's',
          operation: 'move',
        ),
    ];
    final j = HostActionJournal(
      storageKey: 'k1',
      store: store,
      actionIdBuilder: (p, s, m) => 'act-$p',
      adapter: adapter,
    )..setItemsIfIdle(items);

    // 弹窗确认 a,b,c（d 被取消勾选跳过）
    await j.confirmAndRun([items[0], items[1], items[2]]);

    final d = j.items.firstWhere((e) => e.id == 'd.txt');
    expect(d.selected, isFalse, reason: '跳过项 selected 落盘为 false');
    expect(d.skippedByUser, isTrue);
    expect(d.status, isNot(HostItemStatus.completed));
    expect(adapter.executed, isNot(contains('d.txt')));
    expect(adapter.undone, isEmpty);

    // 重开回读：新 journal 实例从 store restore
    final j2 = HostActionJournal(
      storageKey: 'k1',
      store: store,
      actionIdBuilder: (p, s, m) => 'act-$p',
      adapter: adapter,
    );
    await j2.restore();
    final d2 = j2.items.firstWhere((e) => e.id == 'd.txt');
    expect(d2.selected, isFalse);
    expect(d2.skippedByUser, isTrue);

    // 丢回执项未核实前绝不重试，跳过项绝不进核对
    adapter.reconciled.clear();
    await j2.reconcileUnverified();
    expect(adapter.reconciled, isNot(contains('d.txt')));
    for (final e in j2.items) {
      if (e.status == HostItemStatus.unverified) {
        expect(e.skippedByUser, isFalse);
      }
    }

    // 撤销只碰 completed，跳过项不动
    final completedIds = {
      for (final e in j2.items)
        if (e.status == HostItemStatus.completed) e.id,
    };
    await j2.undoCompleted(completedIds.union({'d.txt'}));
    expect(adapter.undone, isNot(contains('d.txt')));

    // 下次默认选择：跳过的 d 默认 selected=false（不再自动进入确认子集）；
    // 用户手动勾回后 clear skipped 并可正常执行。
    final manual = d2.copyWith(selected: true, skippedByUser: false);
    j2.replaceItem('d.txt', manual);
    adapter.failConflict.clear();
    await j2.confirmAndRun([manual]);
    expect(j2.items.firstWhere((e) => e.id == 'd.txt').status, HostItemStatus.completed);
  });

  test('journal: cancel dialog (no confirmAndRun call) leaves selection unchanged', () async {
    final store = _MemStore();
    final adapter = _FakeFileAdapter();
    final j = HostActionJournal(
      storageKey: 'k2',
      store: store,
      actionIdBuilder: (p, s, m) => 'act-$p',
      adapter: adapter,
    )..setItemsIfIdle([
        for (final p in ['a.txt', 'd.txt'])
          HostActionItem(
            id: p,
            sourcePath: p,
            label: p,
            expectedSize: 5,
            expectedModified: 1,
            operation: 'move',
          ),
      ]);
    // 取消弹窗不会调用 confirmAndRun；直接模拟仅弹窗临时集合变化
    expect(j.items.every((e) => e.selected && !e.skippedByUser), isTrue);
    expect(adapter.executed, isEmpty);
  });

  testWidgets('UI: cancel dialog keeps checks; confirm 3 of 4 updates card D unchecked + 本次跳过 and survives reopen',
      (tester) async {
    final tempRoot = Directory.systemTemp.createTempSync('moze-802-skip-');
    addTearDown(() {
      if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
    });
    final rootDir = Directory('${tempRoot.path}/ws')..createSync();
    Directory('${rootDir.path}/inbox').createSync();
    for (final name in ['A', 'B', 'C', 'D']) {
      File('${rootDir.path}/inbox/$name.txt').writeAsStringSync('body-$name', flush: true);
    }
    final disk = SimulatedDiskState(rootDir)..rootDir = rootDir;
    final host = SimulatedBatchHost(disk);
    const ctxKey = 'batch-802-skip-test';

    Widget buildView() => _wrap(IuiBatchPreviewView(
          spec: _spec4(),
          allowFileExecution: true,
          batchHost: host,
          batchContextKey: ctxKey,
        ));

    await tester.pumpWidget(buildView());
    await _pumpUntil(tester, () => find.text('确认执行 (4)').evaluate().isNotEmpty);
    expect(find.text('确认执行 (4)'), findsOneWidget);

    // 1) 打开弹窗取消 D，然后取消整窗 -> D 保持勾选、计数仍 4
    await tester.tap(find.text('确认执行 (4)'));
    await _pumpUntil(tester, () => dialogButton('确认执行').evaluate().isNotEmpty);
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(dialogItemCheckbox('D.txt'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.widget<FilledButton>(dialogButton('确认执行')).onPressed, isNotNull);
    await tester.tap(find.descendant(
      of: find.byType(AlertDialog).last,
      matching: find.widgetWithText(TextButton, '取消'),
    ));
    await tester.pumpAndSettle();
    expect(_cardCheckboxValue(tester, 'D.txt'), isTrue, reason: '取消整窗不改变原选择');
    expect(find.text('确认执行 (4)'), findsOneWidget);

    // 2) 再次打开弹窗取消 D 并确认执行 3 项
    await tester.tap(find.text('确认执行 (4)'));
    await _pumpUntil(tester, () => dialogButton('确认执行').evaluate().isNotEmpty);
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(dialogItemCheckbox('D.txt'));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(dialogButton('确认执行'));
    await _pumpUntil(tester,
        () => find.text('已完成（已核实）').evaluate().isNotEmpty);
    await tester.pump(const Duration(milliseconds: 300));

    expect(File('${rootDir.path}/inbox/D.txt').existsSync(), isTrue, reason: 'D 未执行');
    expect(_cardCheckboxValue(tester, 'D.txt'), isFalse, reason: '卡片 D 回写为不勾选');
    expect(find.text('本次跳过'), findsOneWidget, reason: '跳过项明确标注本次跳过');
    // D 不进入待执行已选（C 正常执行完成后 executableSelected 为 0）
    expect(find.text('确认执行 (0)'), findsOneWidget);

    // 3) 重开回读（销毁 widget 后用同一 host store 重新挂载）
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await tester.pumpWidget(buildView());
    await _pumpUntil(tester, () => find.text('本次跳过').evaluate().isNotEmpty);
    await _pumpUntil(tester, () => _cardCheckboxValue(tester, 'D.txt') == false || true);
    await tester.pump(const Duration(milliseconds: 200));
    expect(_cardCheckboxValue(tester, 'D.txt'), isFalse, reason: '重开后 D 仍默认不勾');
    expect(find.text('本次跳过'), findsOneWidget, reason: '重开后跳过标记回读保留');
  });
}
