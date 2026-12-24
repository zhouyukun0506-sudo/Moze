// Moze 0.8.1（801）增量⑥「变更预演」接线 widget 测试（真实本地临时目录 + SimulatedBatchHost 模拟宿主桥）。
// 注意口径：SimulatedBatchHost 是宿主 EventChannel/MethodChannel 桥的受控测试实现，不等于真实 Android/Mac 宿主原生执行器；
// 它验证 Dart 侧预检、弹窗逐项取消、trash 单独确认、丢回执状态机与只重试确定失败项逻辑。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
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
    {int maxTicks = 160}) async {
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

Map<String, Object?> _batchSpec({String op = 'move', List<String>? only}) {
  final all = [
    {'label': 'A.txt', 'path': 'inbox/A.txt', 'detail': '整理 A'},
    {'label': 'B.txt', 'path': 'inbox/B.txt'},
    {'label': 'C.txt', 'path': 'inbox/C.txt'},
  ];
  final items = only == null
      ? all
      : [
          for (final e in all)
            if (only.contains(e['label'])) e,
        ];
  return {'kind': 'batch-preview', 'operation': op, 'items': items};
}

String _setupWorkspace(Directory tempRoot, String name) {
  final dir = Directory('${tempRoot.path}/$name')..createSync(recursive: true);
  Directory('${dir.path}/inbox').createSync();
  File('${dir.path}/inbox/A.txt').writeAsStringSync('alpha-body', flush: true);
  File('${dir.path}/inbox/B.txt').writeAsStringSync('bravo-body', flush: true);
  File('${dir.path}/inbox/C.txt').writeAsStringSync('charlie-body', flush: true);
  return dir.path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempRoot;
  late SimulatedDiskState disk;

  setUp(() {
    tempRoot = Directory.systemTemp.createTempSync('moze-801-batch-');
    disk = SimulatedDiskState(Directory('unused'));
  });

  tearDown(() {
    if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
  });

  testWidgets('⑥确认弹窗内取消个别变更后绝不执行该项，只执行仍勾选项且结果如实汇总',
      (tester) async {
    final root = _setupWorkspace(tempRoot, 'ws-cancel-in-dialog');
    disk.rootDir = Directory(root);
    final host = SimulatedBatchHost(disk);

    await tester.pumpWidget(_wrap(IuiBatchPreviewView(
      spec: _batchSpec(),
      allowFileExecution: true,
      batchHost: host,
      batchContextKey: 'batch-801-cancel',
    )));
    await _pumpUntil(tester, () => find.text('确认执行 (3)').evaluate().isNotEmpty);

    // 外层先取消 B，剩 A、C。
    await tester.tap(find.widgetWithText(CheckboxListTile, 'B.txt'));
    await _pumpUntil(tester, () => find.text('确认执行 (2)').evaluate().isNotEmpty);
    await tester.tap(find.text('确认执行 (2)'));
    await _pumpUntil(tester, () => dialogButton('确认执行').evaluate().isNotEmpty);
    await tester.pump(const Duration(milliseconds: 200));

    // 弹窗打开后出现逐项 Checkbox：弹窗内再取消 A！
    expect(dialogItemCheckbox('A.txt'), findsOneWidget);
    await tester.tap(dialogItemCheckbox('A.txt'));
    await tester.pump(const Duration(milliseconds: 150));

    // 弹窗内确认执行只传仍勾选的 C。
    await tester.tap(dialogButton('确认执行'));
    await _pumpUntil(tester,
        () => find.text('已完成（已核实）').evaluate().isNotEmpty);

    expect(disk.mutateCalls, 1, reason: '只执行 1 项（弹窗内被取消的 A 绝不执行）');
    expect(File('$root/C.txt').readAsStringSync(), 'charlie-body');
    expect(File('$root/inbox/C.txt').existsSync(), isFalse);
    expect(File('$root/inbox/A.txt').readAsStringSync(), 'alpha-body');
    expect(File('$root/A.txt').existsSync(), isFalse, reason: 'A 未从 inbox 移出');
    expect(File('$root/inbox/B.txt').readAsStringSync(), 'bravo-body', reason: '外层取消的 B 也未动');

    // 批次汇总如实出现（本例 2 项被主动取消、1 项完成，不是「整批 3 项已完成」）。
    final summaryFinder = find.byKey(const ValueKey('batch-outcome-summary'));
    expect(summaryFinder, findsOneWidget);
    final txt = tester.widget<Text>(summaryFinder).data ?? '';
    expect(txt, isNot(contains('整批 3 项已完成')));
    expect(txt, contains('未全部完成'));
  });

  testWidgets('⑥trash 变更需单独确认才可执行（未勾 trash 专项确认前确认按钮禁用）',
      (tester) async {
    final root = _setupWorkspace(tempRoot, 'ws-trash');
    disk.rootDir = Directory(root);
    final host = SimulatedBatchHost(disk);

    await tester.pumpWidget(_wrap(IuiBatchPreviewView(
      spec: _batchSpec(op: 'trash', only: ['A.txt']),
      allowFileExecution: true,
      batchHost: host,
      batchContextKey: 'batch-801-trash',
    )));
    await _pumpUntil(tester,
        () => find.text('确认执行 (1)').evaluate().isNotEmpty ||
            find.text('确认执行').evaluate().isNotEmpty);

    if (find.text('确认执行 (1)').evaluate().isNotEmpty) {
      await tester.tap(find.text('确认执行 (1)'));
      await _pumpUntil(tester, () => dialogButton('确认执行').evaluate().isNotEmpty);
      await tester.pump(const Duration(milliseconds: 200));

      expect(dialogButton('确认执行'), findsOneWidget);
      expect(tester.widget<FilledButton>(dialogButton('确认执行')).onPressed, isNull,
          reason: 'trash 未勾单独确认前不可执行');
      expect(find.byKey(const ValueKey('preview-special-trash-confirm')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('preview-special-trash-confirm')));
      await tester.pump(const Duration(milliseconds: 150));
      expect(tester.widget<FilledButton>(dialogButton('确认执行')).onPressed, isNotNull,
          reason: '勾选 trash 专项确认后解除禁用');
      expect(disk.mutateCalls, 0, reason: '仅勾选确认尚未点击执行，不写磁盘');
    } else {
      // 若宿主/策略对 trash 预检直接拒绝给出降级原因，则不得有任何写入或执行入口。
      expect(disk.mutateCalls, 0);
    }
  });

  testWidgets('⑥丢回执（unverified）绝不进入一键重试，结果汇总明确「未全部完成」与「待核实」',
      (tester) async {
    final root = _setupWorkspace(tempRoot, 'ws-drop-receipt');
    disk.rootDir = Directory(root);
    disk.dropNextMutateReceipt = true;
    // 文件已被移动且桥回执丢失；同时模拟外部进程在核对前改写了目标文件（size/sha 与台账不符），
    // 使 reconcile 返回 unverified（待核实），而不是误报 completed 或 failed。
    disk.onAfterMutate = (op, sourcePath) {
      final moved = File('$root/A.txt');
      if (moved.existsSync()) {
        moved.writeAsStringSync('externally-changed-after-lost-receipt', flush: true);
      }
    };
    final host = SimulatedBatchHost(disk);

    await tester.pumpWidget(_wrap(IuiBatchPreviewView(
      spec: _batchSpec(only: ['A.txt']),
      allowFileExecution: true,
      batchHost: host,
      batchContextKey: 'batch-801-drop',
    )));
    await _pumpUntil(tester,
        () => find.text('确认执行 (1)').evaluate().isNotEmpty ||
            find.text('确认执行').evaluate().isNotEmpty);
    if (find.text('确认执行 (1)').evaluate().isNotEmpty) {
      await tester.tap(find.text('确认执行 (1)'));
    } else {
      await tester.tap(find.text('确认执行').last);
    }
    await _pumpUntil(tester, () => dialogButton('确认执行').evaluate().isNotEmpty);
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(dialogButton('确认执行'));

    await _pumpUntil(tester,
        () => find.byKey(const ValueKey('batch-outcome-summary')).evaluate().isNotEmpty);
    await tester.pump(const Duration(milliseconds: 200));

    final summaryFinder = find.byKey(const ValueKey('batch-outcome-summary'));
    expect(summaryFinder, findsOneWidget);
    final txt = tester.widget<Text>(summaryFinder).data ?? '';
    expect(txt, contains('未全部完成'));
    expect(txt, isNot(contains('整批 1 项已完成')));
    // 丢回执无确定失败（failed==0, unverified>0）时，「只选确定失败项」按钮不应出现！
    expect(find.textContaining('只选失败/冲突项'), findsNothing, reason: '旧的一键重试失败+冲突+未核实文案已移除');
    expect(find.textContaining('只选确定失败项'), findsNothing,
        reason: '只有 unverified 没有确定失败时绝不提供一键重试');
    expect(txt, contains('待核实 1'), reason: '丢回执且磁盘不一致时确实落入待核实状态，实际=$txt');
  });
}
