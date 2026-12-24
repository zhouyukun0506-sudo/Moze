import 'dart:io';


import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/core/sha256_digest.dart';
import 'package:openmausbot_flutter/features/actions/email_draft_controller.dart';
import 'package:openmausbot_flutter/features/actions/host_action_journal.dart';
import 'package:openmausbot_flutter/features/iui/iui_card.dart';
import 'package:openmausbot_flutter/features/iui/iui_table_tools.dart';

import 'support/simulated_batch_host.dart';


class _MemoryMailAdapter implements MailTransportAdapter {
  final Map<String, Map<String, Object?>> byId = {};
  var counter = 0;

  @override
  String get evidenceLabel => '隔离内存邮箱适配器回读通过';

  @override
  Future<Map<String, Object?>> sendMessage(EmailDraftData draft, String actionId) async {
    for (final m in byId.values) {
      if (m['actionId'] == actionId) {
        return {'messageId': m['messageId'], 'accepted': draft.to, 'rejected': <String>[], 'deduplicated': true};
      }
    }
    counter++;
    final id = '<mem-$counter@loopback>';
    byId[id] = {
      'messageId': id,
      'actionId': actionId,
      'draft': draft.toJson(),
    };
    return {'messageId': id, 'accepted': draft.to, 'rejected': <String>[], 'filed': true};
  }

  @override
  Future<Map<String, Object?>?> findByActionId(String actionId) async {
    for (final m in byId.values) {
      if (m['actionId'] == actionId) return m;
    }
    return null;
  }

  @override
  Future<Map<String, Object?>?> readSentMessage(String messageId) async => byId[messageId];
}

Widget _wrap(Widget child) => MaterialApp(
      debugShowCheckedModeBanner: false,
      locale: const Locale('zh'),
      supportedLocales: const [Locale('en'), Locale('zh')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: Scaffold(
        body: SingleChildScrollView(
          child: Padding(padding: const EdgeInsets.all(12), child: child),
        ),
      ),
    );

Future<void> _pumpUntil(WidgetTester tester, bool Function() cond,
    {int maxTicks = 150}) async {
  for (var i = 0; i < maxTicks; i++) {
    await tester.pump(const Duration(milliseconds: 50));
    if (cond()) return;
  }
}

void main() {
  late Directory tempRoot;
  late SimulatedDiskState disk;

  setUp(() {
    tempRoot = Directory.systemTemp.createTempSync('moze-p02-w-');
    disk = SimulatedDiskState(tempRoot)
      ..emailStatus = {
        'state': 'connected',
        'accounts': [
          {'address': 'me@example.test', 'smtpHost': 'smtp.example.test', 'imapHost': 'imap'},
          {'address': 'ro@example.test', 'imapHost': 'imap', 'sendingProblem': '未配置 SMTP'},
        ],
      };
  });

  tearDown(() {
    if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
  });

  testWidgets('doc review binds verified file, merges decisions, saves copy with readback, no overwrite and conflict guard',
      (tester) async {
    Directory('${tempRoot.path}/inbox').createSync();
    Directory('${tempRoot.path}/other').createSync();
    final src = File('${tempRoot.path}/inbox/contract.txt')
      ..writeAsStringSync('原文第一段\n\n原文第二段', flush: true);
    final sameName = File('${tempRoot.path}/other/contract.txt')
      ..writeAsStringSync('另一目录同名但完全不同的文件内容', flush: true);
    final host = SimulatedBatchHost(disk);

    await tester.pumpWidget(_wrap(IuiDocReviewView(
      spec: const {
        'kind': 'doc-review',
        'path': 'inbox/contract.txt',
        'edits': [
          {'section': '第1段', 'before': '原文第一段', 'after': '修改后第一段'},
          {'section': '第2段', 'before': '原文第二段', 'after': '修改后第二段'},
        ],
      },
      allowWorkspaceActions: true,
      reviewHost: host,
      contextKey: 'doc-review-1',
    )));
    final expectedSha = sha256HexOfString('原文第一段\n\n原文第二段').substring(0, 12);
    await _pumpUntil(tester, () => find.textContaining(expectedSha).evaluate().isNotEmpty);
    expect(find.textContaining('inbox/contract.txt'), findsWidgets);
    expect(find.textContaining(expectedSha), findsOneWidget);
    expect(sameName.readAsStringSync(), '另一目录同名但完全不同的文件内容');

    // Accept section 1, keep section 2 original.
    final quietChips = find.text('采纳');
    expect(quietChips, findsNWidgets(2));
    await tester.tap(quietChips.first);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.text('保留原文').last);
    await tester.pump(const Duration(milliseconds: 100));

    await tester.tap(find.text('另存采纳副本'));
    await _pumpUntil(tester, () => find.textContaining('已另存副本并回读核实').evaluate().isNotEmpty);
    final copy1 = File('${tempRoot.path}/inbox/contract-审阅.txt');
    expect(copy1.existsSync(), isTrue);
    expect(copy1.readAsStringSync(), '修改后第一段\n\n原文第二段');
    expect(src.readAsStringSync(), '原文第一段\n\n原文第二段', reason: 'original must not be overwritten');
    expect(find.text('打开副本'), findsOneWidget);

    // Save a second time with different decision -> new numbered file, first untouched.
    await tester.tap(find.text('采纳').last);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.text('另存采纳副本'));
    await _pumpUntil(tester, () => File('${tempRoot.path}/inbox/contract-审阅 (1).txt').existsSync());
    expect(copy1.readAsStringSync(), '修改后第一段\n\n原文第二段');
    expect(File('${tempRoot.path}/inbox/contract-审阅 (1).txt').readAsStringSync(),
        '修改后第一段\n\n修改后第二段');

    await tester.tap(find.text('打开副本'));
    await _pumpUntil(tester, () => disk.openFileCalls > 0);
    expect(disk.openedPaths.last, isNot(sameName.path));

    // Version change on source after review blocks saving further copies.
    src.writeAsStringSync('用户在审阅期间把源文件改了且长度不同', flush: true);
    final copyCountBefore = Directory('${tempRoot.path}/inbox')
        .listSync()
        .where((e) => e.path.contains('审阅'))
        .length;
    await tester.tap(find.text('另存采纳副本'));
    await _pumpUntil(tester, () => find.text('副本未确认').evaluate().isNotEmpty);
    expect(find.text('副本未确认'), findsOneWidget);
    expect(
      Directory('${tempRoot.path}/inbox').listSync().where((e) => e.path.contains('审阅')).length,
      copyCountBefore,
    );

    // Restart with same contextKey -> receipt restored from widget state without re-write.
    final createCallsBefore = disk.createTextCalls;
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(_wrap(IuiDocReviewView(
      spec: const {
        'kind': 'doc-review',
        'path': 'inbox/contract.txt',
        'edits': [
          {'section': '第1段', 'before': '原文第一段', 'after': '修改后第一段'},
        ],
      },
      allowWorkspaceActions: true,
      reviewHost: SimulatedBatchHost(disk),
      contextKey: 'doc-review-1',
    )));
    await _pumpUntil(tester, () => find.text('最终副本已回读核实').evaluate().isNotEmpty);
    expect(find.textContaining('最终副本'), findsWidgets);
    expect(disk.createTextCalls, createCallsBefore);
  });

  testWidgets('spreadsheet selects columns, cleans to preview, confirms write, exports CSV with reopen verify',
      (tester) async {
    final host = SimulatedBatchHost(disk);
    await tester.pumpWidget(_wrap(IuiSpreadsheetView(
      spec: const {
        'kind': 'spreadsheet',
        'filename': 'budget.csv',
        'columns': ['项目', '金额', '倍数'],
        'rows': [
          ['甲', ' 1,000 ', 2],
          ['乙', 20, 3],
          ['合计', '=SUM(B2:B3)', 0],
        ],
      },
      spreadsheetHost: host,
      allowWorkspaceExport: true,
      contextKey: 'sheet-1',
    )));
    await tester.pump(const Duration(milliseconds: 200));

    // Column chip deselect 倍数.
    await tester.tap(find.widgetWithText(IuiQuietChip, '倍数'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.textContaining('C · 倍数'), findsNothing);

    // Clean selected column puts staged preview, not committed.
    await tester.tap(find.text('清洗所选列'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.textContaining('待写入变更预览（1 处）'), findsOneWidget);
    expect(find.textContaining('1,000'), findsWidgets);

    // Attempt CSV export while draft edits pending -> blocked with zero createText calls.
    await tester.tap(find.text('导出 CSV 并回读验证'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(disk.createTextCalls, 0);

    // Commit staged writes -> formula evaluates with cleaned value.
    await tester.tap(find.text('确认写入表格'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.textContaining('待写入变更预览'), findsNothing);

    // Filter rows.
    await tester.enterText(find.widgetWithText(TextField, '筛选行…'), '乙');
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.textContaining('显示 1/3 行'), findsOneWidget);
    await tester.enterText(find.widgetWithText(TextField, '筛选行…'), '');
    await tester.pump(const Duration(milliseconds: 100));

    // Export CSV and reopen parse verify.
    await tester.tap(find.text('导出 CSV 并回读验证'));
    await _pumpUntil(tester, () => find.text('导出已核实').evaluate().isNotEmpty);
    expect(find.textContaining('已导出并重新打开解析验证一致（3 行 × 2 列）'), findsOneWidget);
    final csvFiles = Directory(tempRoot.path)
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('.csv'))
        .toList();
    expect(csvFiles.length, 1);
    final parsed = parseCsvTable(csvFiles.single.readAsStringSync());
    expect(parsed.first, ['项目', '金额']);
    expect(parsed.length, 4);

    // Second export never overwrites first.
    await tester.tap(find.text('导出 CSV 并回读验证'));
    await _pumpUntil(tester, () => Directory(tempRoot.path).listSync().whereType<File>().where((f) => f.path.endsWith('.csv')).length == 2);
    expect(csvFiles.single.readAsStringSync(), isNotEmpty);

    // Preview mode has no export button and zero writes.
    await tester.pumpWidget(_wrap(IuiSpreadsheetView(
      spec: const {'kind': 'spreadsheet', 'columns': ['A'], 'rows': [['1']]},
      spreadsheetHost: host,
      allowWorkspaceExport: false,
    )));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('导出 CSV 并回读验证'), findsNothing);
  });

  testWidgets('live email card uses verified account, edits body, adapter send readback and unsendable account guard',
      (tester) async {
    final adapter = _MemoryMailAdapter();
    final host = SimulatedBatchHost(disk);

    await tester.pumpWidget(_wrap(FlutterIuiCard(
      messageId: 'msg-email-p02',
      stateScope: 'local',
      root: const {
        'kind': 'email-draft',
        'account': 'me@example.test',
        'to': 'client@example.test',
        'subject': '合同',
        'body': '初稿正文',
      },
      rev: 0,
      batchHost: host,
      emailAdapter: adapter,
      allowFileActions: true,
      onPress: (_, __) async {},
      onPrompt: (_) {},
    )));
    await _pumpUntil(tester, () => find.textContaining('已核实账户 me@example.test').evaluate().isNotEmpty);

    final bodyField = find.widgetWithText(TextField, '正文');
    expect(bodyField, findsOneWidget);
    await tester.enterText(bodyField, '修改后的最终正文');
    await tester.pump(const Duration(milliseconds: 100));

    await tester.tap(find.text('确认发送（适配器回读）'));
    await _pumpUntil(tester, () => find.widgetWithText(FilledButton, '确认发送').evaluate().isNotEmpty);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.widgetWithText(FilledButton, '确认发送'));
    await _pumpUntil(tester, () => find.text('已核实发出').evaluate().isNotEmpty);
    expect(adapter.byId.length, 1);
    final sentMap = adapter.byId.values.single['draft'] as Map;
    expect(sentMap['body'], '修改后的最终正文');
    expect(find.textContaining('Message-ID'), findsWidgets);

    // Switch to unsendable account -> send refused with inline explanation; local draft works.
    await tester.pumpWidget(_wrap(FlutterIuiCard(
      messageId: 'msg-email-p02-ro',
      stateScope: 'local',
      root: const {
        'kind': 'email-draft',
        'account': 'me@example.test',
        'to': 'client@example.test',
        'subject': '合同2',
        'body': '正文2',
      },
      rev: 0,
      batchHost: host,
      emailAdapter: adapter,
      allowFileActions: true,
      onPress: (_, __) async {},
      onPrompt: (_) {},
    )));
    await _pumpUntil(tester, () => find.textContaining('已核实账户 me@example.test').evaluate().isNotEmpty);
    final dropdown = find.byType(DropdownButton<String>).first;
    await tester.tap(dropdown);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('ro@example.test（不可发信）').last);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('该账户当前不可发信'), findsOneWidget);
    await tester.tap(find.text('确认发送（适配器回读）'));
    await _pumpUntil(tester, () => find.widgetWithText(FilledButton, '确认发送').evaluate().isNotEmpty);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.widgetWithText(FilledButton, '确认发送'));
    await _pumpUntil(tester, () => find.text('未发出或失败').evaluate().isNotEmpty);
    expect(adapter.byId.length, 1, reason: 'unsendable account must never reach mail server');
    await tester.tap(find.text('保存本机草稿'));
    await _pumpUntil(tester, () => find.textContaining('草稿已保存在本机').evaluate().isNotEmpty);
    expect(adapter.byId.length, 1);
  });
}

