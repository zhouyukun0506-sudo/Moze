import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmausbot_flutter/core/sha256_digest.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/features/iui/iui_batch_action.dart';
import 'package:openmausbot_flutter/features/iui/iui_card.dart';
import 'package:openmausbot_flutter/widgets/moze_theme.dart';

import 'support/simulated_batch_host.dart';

Future<void> _loadFonts(WidgetTester tester) async {
  await tester.runAsync(() async {
    const cjkFont = '/System/Library/Fonts/STHeiti Light.ttc';
    final flutterRoot = Platform.environment['FLUTTER_ROOT'] ??
        '';
    final materialIcons =
        '$flutterRoot/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf';
    final fontMap = <String, String>{
      for (final name in ['Preview', 'NotoSansSC', 'Roboto', '.SF Pro Text', 'sans-serif', 'PingFang SC', 'Noto Sans CJK SC', 'GoogleSans', 'monospace'])
        name: cjkFont,
      'MaterialIcons': materialIcons,
    };
    for (final e in fontMap.entries) {
      final f = File(e.value);
      if (!f.existsSync()) continue;
      final loader = FontLoader(e.key);
      loader.addFont(Future.value(ByteData.sublistView(f.readAsBytesSync())));
      await loader.load();
    }
  });
}

Widget _wrap(Widget child,
        {Brightness brightness = Brightness.light,
        double textScale = 1.0,
        GlobalKey? boundaryKey}) =>
    MaterialApp(
      debugShowCheckedModeBanner: false,
      locale: const Locale('zh'),
      supportedLocales: const [Locale('en'), Locale('zh')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: buildMozeTheme(brightness, amoled: false, platform: TargetPlatform.android),
      home: Scaffold(
        body: MediaQuery(
          data: MediaQueryData(textScaler: TextScaler.linear(textScale)),
          child: SingleChildScrollView(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: RepaintBoundary(key: boundaryKey, child: child),
            ),
          ),
        ),
      ),
    );

Future<void> _pumpUntil(WidgetTester tester, bool Function() condition,
    {int maxTicks = 120}) async {
  for (var i = 0; i < maxTicks; i++) {
    await tester.pump(const Duration(milliseconds: 50));
    if (condition()) return;
  }
}

Map<String, Object?> _batchSpec() => {
      'kind': 'batch-preview',
      'operation': 'move',
      'items': [
        {'label': 'A.txt', 'path': 'inbox/A.txt', 'detail': '模型建议整理'},
        {'label': 'B.txt', 'path': 'inbox/B.txt'},
        {'label': 'C.txt', 'path': 'inbox/C.txt'},
      ],
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempRoot;
  late SimulatedDiskState disk;

  var _wsSeq = 0;

  String setupWorkspace() {
    final dir = Directory('${tempRoot.path}/ws-${++_wsSeq}')..createSync(recursive: true);
    final root = dir.path;
    Directory('$root/inbox').createSync(recursive: true);
    Directory('$root/out').createSync(recursive: true);
    File('$root/inbox/A.txt').writeAsStringSync('alpha-body', flush: true);
    File('$root/inbox/B.txt').writeAsStringSync('bravo-body', flush: true);
    File('$root/inbox/C.txt').writeAsStringSync('charlie-body', flush: true);
    return root;
  }

  setUp(() {
    tempRoot = Directory.systemTemp.createTempSync('moze-p01-widget-');
    disk = SimulatedDiskState(Directory('unused'));
  });

  tearDown(() {
    if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
  });

  testWidgets('preview and gallery environments never touch host or fake receipts', (tester) async {
    final root = setupWorkspace();
    disk.rootDir = Directory(root);
    final host = SimulatedBatchHost(disk);

    await tester.pumpWidget(_wrap(IuiBatchPreviewView(
      spec: _batchSpec(),
      batchHost: host,
      batchContextKey: 'preview-only',
    )));
    expect(find.textContaining('试算预览'), findsOneWidget);
    await tester.tap(find.textContaining('预览所选'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.textContaining('已记录执行回执'), findsNothing);
    expect(disk.mutateCalls, 0);
    expect(disk.getWidgetCalls, 0);
    expect(disk.widgetState, isEmpty);

    // Exact gallery path: persistState false, previewOnly false for non-link cards.
    var onPressCalls = 0, onPromptCalls = 0;
    await tester.pumpWidget(_wrap(FlutterIuiCard(
      messageId: 'sample-0',
      root: _batchSpec(),
      rev: 0,
      persistState: false,
      previewOnly: false,
      onPress: (_, __) async => onPressCalls++,
      onPrompt: (_) => onPromptCalls++,
    )));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(find.textContaining('预览所选'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(onPressCalls, 0);
    expect(onPromptCalls, 0);
    expect(find.textContaining('已记录执行回执'), findsNothing);
    expect(disk.mutateCalls, 0);
  });

  testWidgets('gallery email draft never offers fake send', (tester) async {
    await tester.pumpWidget(_wrap(FlutterIuiCard(
      messageId: 'sample-mail',
      root: const {'kind': 'email-draft', 'to': 'a@example.com', 'subject': 'Hi', 'body': 'Body'},
      rev: 0,
      persistState: false,
      onPress: (_, __) async {},
      onPrompt: (_) {},
    )));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.textContaining('保存本机草稿'), findsNothing);
    expect(find.textContaining('确认发送'), findsNothing);
    expect(find.text('草稿未发送'), findsOneWidget);
  });

  testWidgets('real batch card moves selected A,C keeps B, then conflict C re-confirm and undo A',
      (tester) async {
    Finder dialogButton(String text) => find.descendant(
          of: find.byType(AlertDialog).last,
          matching: find.widgetWithText(FilledButton, text),
        );

    final root = setupWorkspace();
    disk.rootDir = Directory(root);
    final host = SimulatedBatchHost(disk);

    await tester.pumpWidget(_wrap(IuiBatchPreviewView(
      spec: _batchSpec(),
      allowFileExecution: true,
      batchHost: host,
      batchContextKey: 'live-batch-1',
    )));
    await _pumpUntil(tester, () => find.text('确认执行 (3)').evaluate().isNotEmpty);
    expect(find.text('确认执行 (3)'), findsOneWidget);

    await tester.tap(find.widgetWithText(CheckboxListTile, 'B.txt'));
    await _pumpUntil(tester, () => find.text('确认执行 (2)').evaluate().isNotEmpty);
    expect(find.text('确认执行 (2)'), findsOneWidget);

    await tester.tap(find.text('确认执行 (2)'));
    await _pumpUntil(tester, () => dialogButton('确认执行').evaluate().isNotEmpty);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.textContaining('inbox/A.txt'), findsWidgets);
    expect(find.textContaining('inbox/C.txt'), findsWidgets);
    expect(find.descendant(
            of: find.byType(AlertDialog).last,
            matching: find.textContaining('inbox/B.txt')),
        findsNothing);

    await tester.tap(dialogButton('确认执行'));
    await _pumpUntil(tester, () => find.text('已完成（已核实）').evaluate().length == 2);
    expect(File('$root/A.txt').readAsStringSync(), 'alpha-body');
    expect(File('$root/C.txt').readAsStringSync(), 'charlie-body');
    expect(File('$root/inbox/A.txt').existsSync(), isFalse);
    expect(File('$root/inbox/B.txt').readAsStringSync(), 'bravo-body');
    expect(disk.mutateCalls, 2);
    expect(find.text('撤销 A.txt'), findsOneWidget);

    // Fresh workspace for conflict + re-confirm + undo.
    final root2 = Directory('${tempRoot.path}/conflict-ui')..createSync();
    disk.rootDir = root2;
    Directory('${root2.path}/inbox').createSync();
    Directory('${root2.path}/out').createSync();
    File('${root2.path}/inbox/A.txt').writeAsStringSync('a2', flush: true);
    File('${root2.path}/inbox/B.txt').writeAsStringSync('b2', flush: true);
    File('${root2.path}/inbox/C.txt').writeAsStringSync('c2', flush: true);
    disk.onAfterMutate = (op, p) {
      if (p.endsWith('inbox/A.txt')) {
        File('${root2.path}/inbox/C.txt').writeAsStringSync('c2-after-confirm-longer', flush: true);
      }
    };
    await tester.pumpWidget(_wrap(IuiBatchPreviewView(
      spec: _batchSpec(),
      allowFileExecution: true,
      batchHost: SimulatedBatchHost(disk),
      batchContextKey: 'live-batch-conflict',
    )));
    await _pumpUntil(tester, () => find.text('确认执行 (3)').evaluate().isNotEmpty);
    await tester.tap(find.widgetWithText(CheckboxListTile, 'B.txt'));
    await _pumpUntil(tester, () => find.text('确认执行 (2)').evaluate().isNotEmpty);
    await tester.tap(find.text('确认执行 (2)'));
    await _pumpUntil(tester, () => dialogButton('确认执行').evaluate().isNotEmpty);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(dialogButton('确认执行'));
    await _pumpUntil(tester, () => find.text('冲突已暂停').evaluate().isNotEmpty);
    expect(find.text('冲突已暂停'), findsOneWidget);
    expect(File('${root2.path}/inbox/C.txt').readAsStringSync(), 'c2-after-confirm-longer');
    expect(File('${root2.path}/A.txt').readAsStringSync(), 'a2');

    // Re-confirm only C.
    disk.onAfterMutate = null;
    await tester.tap(find.text('确认执行 (1)'));
    await _pumpUntil(tester, () => dialogButton('确认执行').evaluate().isNotEmpty);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(dialogButton('确认执行'));
    await _pumpUntil(tester, () => find.text('已完成（已核实）').evaluate().length == 2);
    expect(File('${root2.path}/C.txt').readAsStringSync(), 'c2-after-confirm-longer');
    expect(Directory('${root2.path}').listSync().whereType<File>().length, 2);

    // Undo A separately.
    await tester.tap(find.text('撤销 A.txt'));
    await _pumpUntil(tester, () => dialogButton('撤销').evaluate().isNotEmpty);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(dialogButton('撤销'));
    await _pumpUntil(tester, () => find.text('已撤销').evaluate().isNotEmpty);
    expect(File('${root2.path}/inbox/A.txt').readAsStringSync(), 'a2');
    expect(File('${root2.path}/A.txt').existsSync(), isFalse);
    expect(find.text('已撤销'), findsOneWidget);
    expect(find.text('已完成（已核实）'), findsOneWidget);
  });

  testWidgets('old client or remote offline workspace degrades explicitly with zero writes', (tester) async {
    final root = setupWorkspace();
    disk.rootDir = Directory(root);
    disk.supportsLedger = false;
    await tester.pumpWidget(_wrap(IuiBatchPreviewView(
      spec: _batchSpec(),
      allowFileExecution: true,
      batchHost: SimulatedBatchHost(disk),
      batchContextKey: 'old-client',
    )));
    await _pumpUntil(tester, () => find.textContaining('降级为仅预览').evaluate().isNotEmpty);
    expect(find.textContaining('不支持可核对逐项批量执行'), findsOneWidget);
    expect(find.textContaining('确认执行'), findsNothing);
    expect(disk.mutateCalls, 0);

    final remote = SimulatedDiskState(Directory(root))
      ..mode = 'mac'
      ..workspaceId = 'mac-remote';
    await tester.pumpWidget(_wrap(IuiBatchPreviewView(
      spec: _batchSpec(),
      allowFileExecution: true,
      batchHost: SimulatedBatchHost(remote),
      batchContextKey: 'remote-client',
    )));
    await _pumpUntil(tester, () => find.textContaining('降级为仅预览').evaluate().isNotEmpty);
    expect(remote.mutateCalls, 0);
  });

  testWidgets('restart card auto-reconciles original actionId without rewriting', (tester) async {
    final root = setupWorkspace();
    disk.rootDir = Directory(root);
    final host = SimulatedBatchHost(disk);
    // Perform a real move via host (creates ledger on disk).
    final src = File('$root/inbox/A.txt');
    final st = src.statSync();
    final actionId = fileBatchActionId(
        batchJournalStorageKey('restart-ctx'), src.path, st.size, st.modified.millisecondsSinceEpoch);
    await host.mutateWorkspaceFile({
      'workspaceRoot': root,
      'operation': 'move',
      'path': src.path,
      'directory': '$root/out',
      'expectedSize': st.size,
      'expectedModified': st.modified.millisecondsSinceEpoch,
      'expectedSha256': sha256HexOfBytes(src.readAsBytesSync()),
      'actionId': actionId,
    });
    expect(disk.mutateCalls, 1);
    final key = batchJournalStorageKey('restart-ctx');
    disk.widgetState[key] = {
      'version': 1,
      'items': [
        {
          'id': 'row-0',
          'sourcePath': src.path,
          'label': 'A.txt',
          'expectedSize': st.size,
          'expectedModified': st.modified.millisecondsSinceEpoch,
          'operation': 'move',
          'directory': '$root/out',
          'actionId': actionId,
          'selected': true,
          'status': 'running',
          'message': '',
        }
      ],
    };
    await tester.pumpWidget(_wrap(IuiBatchPreviewView(
      spec: {'kind': 'batch-preview', 'items': [{'label': 'A.txt', 'path': 'inbox/A.txt'}]},
      allowFileExecution: true,
      batchHost: SimulatedBatchHost(disk),
      batchContextKey: 'restart-ctx',
    )));
    await _pumpUntil(tester, () => find.text('已完成（已核实）').evaluate().isNotEmpty);
    expect(disk.mutateCalls, 1, reason: 'restart must only reconcile, never re-write');
    expect(File('$root/out/A.txt').readAsStringSync(), 'alpha-body');
  });

  testWidgets('email draft saves verified local draft and never sends chat command', (tester) async {
    const channel = MethodChannel('com.openmausbot.android/frontend');
    final saved = <String, Map<String, Object?>>{};
    var pressCalls = 0;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'saveWidgetState') {
        final args = call.arguments as Map;
        saved['${args['key']}'] = Map<String, Object?>.from(args['state'] as Map);
        return null;
      }
      if (call.method == 'getWidgetState') {
        final key = '${(call.arguments as Map)['key']}';
        return saved[key] ?? <String, Object?>{};
      }
      if (call.method == 'pressChatWidget') pressCalls++;
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));
    var promptCount = 0;

    await tester.pumpWidget(_wrap(FlutterIuiCard(
      messageId: 'm-email-1',
      stateScope: 'local|bot',
      root: const {
        'kind': 'email-draft',
        'to': 'boss@example.com',
        'subject': '周五改期',
        'body': '您好，会议改到周五 16:00，附件合同请查收。',
      },
      rev: 0,
      onPress: (_, __) async {},
      onPrompt: (_) => promptCount++,
    )));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('草稿未发送'), findsOneWidget);
    await tester.tap(find.text('保存本机草稿'));
    await _pumpUntil(tester, () => find.textContaining('邮件未发送').evaluate().length >= 2 || find.textContaining('草稿已保存在本机').evaluate().isNotEmpty);
    expect(find.textContaining('邮件未发送'), findsWidgets);
    expect(saved.length, 1);
    expect(saved.values.single['body'], '您好，会议改到周五 16:00，附件合同请查收。');
    expect('${saved.values.single['message']}', contains('邮件未发送'));
    expect(pressCalls, 0);
    expect(promptCount, 0);
  });

  testWidgets('narrow and wide layouts across brightness, text scale and conflict state have no overflow',
      (tester) async {
    final exportDir = Platform.environment['MOZE_P01_EXPORT'];
    if (exportDir != null && exportDir.isNotEmpty) {
      await _loadFonts(tester);
    }
    final sizes = [320.0, 390.0, 560.0, 880.0];
    final scales = [1.0, 1.3];
    for (final brightness in [Brightness.light, Brightness.dark]) {
      for (final width in sizes) {
        final scale = scales[width == 320.0 ? 1 : 0];
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = Size(width, 1600);
        final root = setupWorkspace();
        disk = SimulatedDiskState(Directory(root));
        await tester.pumpWidget(_wrap(
          Column(
            children: [
              IuiBatchPreviewView(
                spec: _batchSpec(),
                allowFileExecution: true,
                batchHost: SimulatedBatchHost(disk),
                batchContextKey: 'layout-$width-$brightness',
              ),
              const SizedBox(height: 16),
              IuiEmailDraftView(
                spec: const {
                  'kind': 'email-draft',
                  'to': 'verylongrecipientaddress@example-domain.org',
                  'subject': '关于周五下午四点会议改期的确认函',
                  'body': '这是邮件正文预览，保持本地草稿不发送。',
                },
              ),
            ],
          ),
          brightness: brightness,
          textScale: scale,
          boundaryKey: _captureKey,
        ));
        await _pumpUntil(tester, () => find.textContaining('确认执行').evaluate().isNotEmpty);
        expect(tester.takeException(), isNull, reason: 'layout width=$width brightness=$brightness scale=$scale');
        if (exportDir != null && exportDir.isNotEmpty && (width == 320.0 || width == 880.0)) {
          final dir = Directory(exportDir)..createSync(recursive: true);
          await _capture(tester, '${dir.path}/${brightness.name}-$width-batch.png');
        }
        if (exportDir != null && exportDir.isNotEmpty) {
          // Also export email draft card alone at 320 width.
          final dir = Directory(exportDir)..createSync(recursive: true);
          await tester.pumpWidget(_wrap(IuiEmailDraftView(
            spec: const {
              'kind': 'email-draft',
              'to': 'boss@example.com',
              'subject': '周五改期确认',
              'body': '会议已调整到周五 16:00，请查收更新后的合同版本。',
            },
          ), brightness: brightness, boundaryKey: _captureKey));
          await tester.pump(const Duration(milliseconds: 100));
          if (width == 320.0) {
            await _capture(tester, '${dir.path}/${brightness.name}-320-email.png');
          }
        }
      }
    }
    addTearDown(tester.view.reset);
  });

  testWidgets('export conflict and verified receipts screenshots for visual review', (tester) async {
    final exportDir = Platform.environment['MOZE_P01_EXPORT'];
    if (exportDir == null || exportDir.isEmpty) return;
    await _loadFonts(tester);
    addTearDown(tester.view.reset);
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(390, 1700);
    final root = setupWorkspace();
    disk = SimulatedDiskState(Directory(root));
    disk.onAfterMutate = (op, p) {
      if (p.endsWith('inbox/A.txt')) {
        File('$root/inbox/C.txt').writeAsStringSync('c-conflicted-content', flush: true);
      }
    };
    await tester.pumpWidget(_wrap(IuiBatchPreviewView(
      spec: _batchSpec(),
      allowFileExecution: true,
      batchHost: SimulatedBatchHost(disk),
      batchContextKey: 'export-conflict',
    ), boundaryKey: _captureKey));
    await _pumpUntil(tester, () => find.text('确认执行 (3)').evaluate().isNotEmpty);
    await tester.tap(find.widgetWithText(CheckboxListTile, 'B.txt'));
    await _pumpUntil(tester, () => find.text('确认执行 (2)').evaluate().isNotEmpty);
    await tester.tap(find.text('确认执行 (2)'));
    await _pumpUntil(tester, () => find.byType(AlertDialog).evaluate().isNotEmpty);
    await tester.tap(find.widgetWithText(FilledButton, '确认执行'));
    await _pumpUntil(tester, () => find.text('冲突已暂停').evaluate().isNotEmpty);
    final dir = Directory(exportDir)..createSync(recursive: true);
    await _capture(tester, '${dir.path}/phone-light-390-conflict-partial.png');

    // Large font failure/conflict render on narrow 320.
    tester.view.physicalSize = const Size(320, 1800);
    await tester.pumpWidget(_wrap(IuiBatchPreviewView(
      spec: _batchSpec(),
      allowFileExecution: true,
      batchHost: SimulatedBatchHost(SimulatedDiskState(Directory(root))..epoch = 1),
      batchContextKey: 'export-conflict',
    ), brightness: Brightness.dark, textScale: 1.4, boundaryKey: _captureKey));
    await tester.pump(const Duration(milliseconds: 400));
    await _capture(tester, '${dir.path}/phone-dark-320-largefont.png');
    expect(tester.takeException(), isNull);
  });
}

final _captureKey = GlobalKey();

Future<void> _capture(WidgetTester tester, String path) async {
  await tester.pump(const Duration(milliseconds: 50));
  await tester.runAsync(() async {
    final boundary = _captureKey.currentContext?.findRenderObject() as RenderRepaintBoundary?;
    if (boundary == null) throw StateError('no capture boundary');
    final img = await boundary.toImage(pixelRatio: 1.0);
    final data = await img.toByteData(format: ui.ImageByteFormat.png);
    if (data != null) File(path).writeAsBytesSync(data.buffer.asUint8List());
    img.dispose();
  });
}
