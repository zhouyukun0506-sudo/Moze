import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/core/moze_bridge.dart';
import 'package:openmausbot_flutter/core/sha256_digest.dart';
import 'package:openmausbot_flutter/features/iui/iui_card.dart';
import 'package:openmausbot_flutter/workspace_scope.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory wsRoot;
  late Map<String, Object?> widgetState;
  late int createCalls;
  late String mode;
  late bool switchingFlag;
  late bool permissionRevoked;
  late int protocol;

  Map<String, Object?> sourceFileRow() {
    final f = File('${wsRoot.path}/inbox/A.txt');
    final st = f.statSync();
    return {
      'path': f.path,
      'name': 'A.txt',
      'originKind': 'workspace',
      'origin': 'Moze',
      'size': st.size,
      'modified': st.modified.millisecondsSinceEpoch,
    };
  }

  Future<void> pumpRounds(WidgetTester t, [int n = 20]) async {
    for (var i = 0; i < n; i++) {
      await t.pump(const Duration(milliseconds: 50));
    }
  }

  setUp(() {
    wsRoot = Directory.systemTemp.createTempSync('moze-entry-rework-');
    Directory('${wsRoot.path}/inbox').createSync(recursive: true);
    File('${wsRoot.path}/inbox/A.txt').writeAsStringSync('abc');
    widgetState = {};
    createCalls = 0;
    mode = 'local';
    switchingFlag = false;
    permissionRevoked = false;
    protocol = 1;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(mozeFrontendChannel, (call) async {
      final args = call.arguments is Map
          ? Map<String, Object?>.from(call.arguments as Map)
          : <String, Object?>{};
      switch (call.method) {
        case 'getActiveWorkspace':
          if (permissionRevoked) {
            throw PlatformException(code: 'permission_revoked', message: 'revoked');
          }
          return {
            'mode': mode,
            'id': mode == 'local' ? null : 'mac-remote-1',
            'workspaceEpoch': 1,
            'workspaceSwitching': switchingFlag,
          };
        case 'getSurfaceSnapshot':
          if (permissionRevoked) {
            throw PlatformException(code: 'permission_revoked', message: 'revoked');
          }
          return {
            'workspaceRoot': wsRoot.path,
            'workspaceEpoch': 1,
            'fileActionProtocol': protocol,
            'fileOps': protocol >= 1 ? ['move', 'actionLedger'] : ['move'],
            'files': [sourceFileRow()],
            'trashedFiles': const [],
            'error': null,
          };
        case 'readFilePreview':
          final p = '${args['path'] ?? ''}';
          final f = File(p);
          if (!f.existsSync()) return null;
          return f.readAsStringSync();
        case 'createWorkspaceFileText':
          if (permissionRevoked) {
            throw PlatformException(code: 'permission_revoked', message: 'revoked');
          }
          createCalls++;
          final dir = '${args['directory'] ?? wsRoot.path}';
          final name = '${args['fileName']}';
          var target = File('$dir/$name');
          var i = 1;
          final dot = name.lastIndexOf('.');
          final stem = dot > 0 ? name.substring(0, dot) : name;
          final ext = dot > 0 ? name.substring(dot) : '';
          while (target.existsSync()) {
            target = File('$dir/$stem (${i++})$ext');
          }
          final text = '${args['text'] ?? ''}';
          target.writeAsStringSync(text, flush: true);
          final st = target.statSync();
          return {
            'path': target.path,
            'name': target.uri.pathSegments.last,
            'size': st.size,
            'modified': st.modified.millisecondsSinceEpoch,
            'sha256': sha256HexOfString(text),
            'executionCount': 1,
          };
        case 'getWidgetState':
          return widgetState[args['key']];
        case 'saveWidgetState':
          widgetState['${args['key']}'] =
              Map<String, Object?>.from(jsonDecode(jsonEncode(args['state'])) as Map);
          return null;
      }
      return null;
    });
  });

  tearDown(() {
    if (WorkspaceScope.switching) {
      // Best-effort cleanup if a test failed mid-switch.
    }
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(mozeFrontendChannel, null);
    if (wsRoot.existsSync()) wsRoot.deleteSync(recursive: true);
  });

  Widget chatPageStyleCard(
    Map<String, Object?> root, {
    bool allowFileActions = true,
    bool previewOnly = false,
    bool pairedPhone = false,
    String? settledText,
  }) {
    // Mirrors chat_page.dart _buildIuiCardWidget (batchHost intentionally omitted).
    const msgId = 'msg-chat-1';
    return MaterialApp(
      locale: const Locale('zh'),
      supportedLocales: const [Locale('en'), Locale('zh')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: Scaffold(
        body: SingleChildScrollView(
          child: FlutterIuiCard(
            messageId: msgId,
            cardIndex: 0,
            stateScope: 'local|bot1||t1',
            persistState: msgId.isNotEmpty && !previewOnly,
            settledText: settledText,
            allowFileActions: allowFileActions &&
                msgId.isNotEmpty &&
                settledText == null,
            previewOnly: previewOnly,
            pairedPhone: pairedPhone,
            root: root,
            rev: 0,
            onPress: (_, __) async {},
            onPrompt: (_) {},
          ),
        ),
      ),
    );
  }

  const docSpec = <String, Object?>{
    'kind': 'doc-review',
    'path': 'inbox/A.txt',
    'edits': [
      {'section': '1', 'before': 'abc', 'after': 'def'}
    ],
  };
  const sheetSpec = <String, Object?>{
    'kind': 'spreadsheet',
    'columns': ['姓名', '金额'],
    'rows': [
      ['A', '123']
    ],
  };

  testWidgets('chat_page default params: doc-review saves adopted copy and reads back from disk', (t) async {
    await t.pumpWidget(chatPageStyleCard(docSpec));
    await pumpRounds(t);
    final btn = find.text('另存采纳副本');
    expect(btn, findsOneWidget);
    final accept = find.text('采纳');
    if (accept.evaluate().isNotEmpty) {
      await t.ensureVisible(accept.first);
      await t.tap(accept.first);
      await pumpRounds(t, 5);
    }
    await t.ensureVisible(btn);
    await t.tap(btn);
    await pumpRounds(t, 30);
    final outDir = Directory('${wsRoot.path}/inbox');
    final copies = outDir
        .listSync()
        .whereType<File>()
        .where((f) => f.path.contains('审阅'))
        .toList();
    expect(createCalls, 1, reason: 'host createWorkspaceFileText must be called once');
    expect(copies.length, 1);
    expect(copies.single.readAsStringSync(), 'def');
    expect(find.textContaining('已另存副本并回读核实内容一致'), findsOneWidget);
    expect(testerHasException(t), isNull);
  });

  testWidgets('chat_page default params: spreadsheet exports CSV and re-parses readback', (t) async {
    await t.pumpWidget(chatPageStyleCard(sheetSpec));
    await pumpRounds(t);
    final btn = find.text('导出 CSV 并回读验证');
    expect(btn, findsOneWidget);
    await t.ensureVisible(btn);
    await t.tap(btn);
    await pumpRounds(t, 30);
    final csvs = wsRoot
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('.csv'))
        .toList();
    expect(createCalls, 1);
    expect(csvs.length, 1);
    expect(csvs.single.readAsStringSync(), contains('123'));
    expect(find.textContaining('已导出并重新打开解析验证一致'), findsOneWidget);
  });

  testWidgets('boundaries: previewOnly gallery, readOnly, allowFileActions=false, pairedPhone never show write buttons', (t) async {
    for (final widget in [
      chatPageStyleCard(docSpec, previewOnly: true),
      chatPageStyleCard(sheetSpec, previewOnly: true),
      chatPageStyleCard(docSpec, settledText: 'settled'),
      chatPageStyleCard(sheetSpec, settledText: 'settled'),
      chatPageStyleCard(docSpec, allowFileActions: false),
      chatPageStyleCard(sheetSpec, allowFileActions: false),
      chatPageStyleCard(docSpec, pairedPhone: true),
      chatPageStyleCard(sheetSpec, pairedPhone: true),
      MaterialApp(
          home: Scaffold(body: IuiDocReviewView(
              spec: docSpec, readOnly: true, allowWorkspaceActions: true))),
      MaterialApp(
          home: Scaffold(body: IuiSpreadsheetView(
              spec: sheetSpec, readOnly: true, allowWorkspaceExport: true))),
    ]) {
      await t.pumpWidget(const SizedBox.shrink());
      await t.pump();
      await t.pumpWidget(widget);
      await pumpRounds(t, 12);
      expect(find.text('另存采纳副本'), findsNothing);
      expect(find.text('导出 CSV 并回读验证'), findsNothing);
    }
    expect(createCalls, 0);
  });

  testWidgets('old client, remote workspace, switching and revoked permission cannot write even if tapped', (t) async {
    // Old client without actionLedger protocol.
    protocol = 0;
    await t.pumpWidget(chatPageStyleCard(docSpec));
    await pumpRounds(t);
    for (final label in ['另存采纳副本', '导出 CSV 并回读验证']) {
      final f = find.text(label);
      if (f.evaluate().isNotEmpty) {
        await t.ensureVisible(f.first);
        await t.tap(f.first, warnIfMissed: false);
        await pumpRounds(t, 8);
      }
    }
    await t.pumpWidget(chatPageStyleCard(sheetSpec));
    await pumpRounds(t);
    if (find.text('导出 CSV 并回读验证').evaluate().isNotEmpty) {
      await t.ensureVisible(find.text('导出 CSV 并回读验证'));
      await t.tap(find.text('导出 CSV 并回读验证'), warnIfMissed: false);
      await pumpRounds(t, 8);
    }
    expect(createCalls, 0, reason: 'old client must never write');

    // Remote workspace.
    protocol = 1;
    mode = 'mac';
    await t.pumpWidget(const SizedBox.shrink());
    await t.pumpWidget(chatPageStyleCard(sheetSpec));
    await pumpRounds(t);
    if (find.text('导出 CSV 并回读验证').evaluate().isNotEmpty) {
      await t.ensureVisible(find.text('导出 CSV 并回读验证'));
      await t.tap(find.text('导出 CSV 并回读验证'), warnIfMissed: false);
      await pumpRounds(t, 8);
    }
    expect(createCalls, 0, reason: 'remote workspace must never write');

    // Revoke permission AFTER button appeared, before tap.
    mode = 'local';
    await t.pumpWidget(const SizedBox.shrink());
    await t.pumpWidget(chatPageStyleCard(docSpec));
    await pumpRounds(t, 25);
    final docBtn = find.text('另存采纳副本');
    if (docBtn.evaluate().isNotEmpty) {
      permissionRevoked = true;
      await t.ensureVisible(docBtn.first);
      await t.tap(docBtn.first, warnIfMissed: false);
      await pumpRounds(t, 10);
    }
    expect(createCalls, 0, reason: 'revoked permission must block write at click time');

    // Workspace switch in progress after initial load.
    await t.pumpWidget(const SizedBox.shrink());
    permissionRevoked = false;
    await t.pumpWidget(chatPageStyleCard(sheetSpec));
    await pumpRounds(t, 25);
    final transition = WorkspaceScope.beginSwitch();
    final sheetBtn = find.text('导出 CSV 并回读验证');
    if (sheetBtn.evaluate().isNotEmpty) {
      await t.ensureVisible(sheetBtn.first);
      await t.tap(sheetBtn.first, warnIfMissed: false);
      await pumpRounds(t, 10);
    }
    WorkspaceScope.endSwitch(transition);
    expect(createCalls, 0, reason: 'workspace switch must fence export writes');
  });
}

Object? testerHasException(WidgetTester t) => t.takeException();
