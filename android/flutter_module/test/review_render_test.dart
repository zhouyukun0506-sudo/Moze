import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/features/iui/iui_card.dart';
import 'package:openmausbot_flutter/widgets/moze_theme.dart';

import 'support/simulated_batch_host.dart';

Future<void> _fonts(WidgetTester tester) async {
  await tester.runAsync(() async {
    const cjk = '/System/Library/Fonts/STHeiti Light.ttc';
    final flutterRoot = Platform.environment['FLUTTER_ROOT'] ?? '';
    final icons = '$flutterRoot/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf';
    final map = {
      for (final name in ['Preview', 'NotoSansSC', 'Roboto', '.SF Pro Text', 'sans-serif', 'PingFang SC', 'Noto Sans CJK SC', 'GoogleSans', 'monospace']) name: cjk,
      'MaterialIcons': icons,
    };
    for (final e in map.entries) {
      final f = File(e.value);
      if (!f.existsSync()) continue;
      final loader = FontLoader(e.key)..addFont(Future.value(ByteData.sublistView(f.readAsBytesSync())));
      await loader.load();
    }
  });
}

void main() {
  final outDir = Platform.environment['MOZE_P02_EXPORT'];
  testWidgets('P02 email review and spreadsheet render matrix and optional export', (tester) async {
    await _fonts(tester);
    addTearDown(tester.view.reset);
    final tmp = Directory.systemTemp.createTempSync('moze-p02-export');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final disk = SimulatedDiskState(tmp)
      ..emailStatus = {
        'state': 'connected',
        'accounts': [
          {'address': 'me@example.test', 'smtpHost': 'smtp.example.test', 'imapHost': 'imap'},
          {'address': 'ro@example.test', 'imapHost': 'imap', 'sendingProblem': '未配置发件服务器'},
        ],
      };
    final host = SimulatedBatchHost(disk);

    final variants = [
      (name: 'phone-light-390', w: 390.0, b: Brightness.light),
      (name: 'phone-dark-320', w: 320.0, b: Brightness.dark),
      (name: 'mac-light-880', w: 880.0, b: Brightness.light),
    ];
    for (final v in variants) {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = Size(v.w, 1600);
      final bKey = GlobalKey();
      await tester.pumpWidget(MaterialApp(
        locale: const Locale('zh'),
        supportedLocales: const [Locale('en'), Locale('zh')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        theme: buildMozeTheme(v.b, amoled: false, platform: v.w >= 560 ? TargetPlatform.macOS : TargetPlatform.android),
        home: Scaffold(
          body: SingleChildScrollView(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: RepaintBoundary(
                key: bKey,
                child: MediaQuery(data: MediaQueryData(size:Size(v.w,1600),textScaler:TextScaler.linear(v.w==320 ? 1.35 : 1)),child:Material(child: Column(children: [
                  FlutterIuiCard(
                    messageId: 'em-${v.name}', root: const {
                      'kind': 'email-draft', 'to': 'client@example.test', 'subject': '周五 16:00 会议改期确认',
                      'body': '您好，会议已调整到周五 16:00，更新后的合同请见附件（本机草稿未发送）。',
                      'attachments': [{'name': 'contract-v2.pdf'}],
                    }, rev: 0, allowFileActions: true, batchHost: host, onPress: (_, __) async {}, onPrompt: (_) {},
                  ),
                  const SizedBox(height: 16),
                  IuiSpreadsheetView(
                    spec: const {'kind': 'spreadsheet', 'columns': ['项目', '金额', '状态'], 'rows': [
                      ['合同 A', '1200', '待确认'], ['合同 B', '800', '已核对'], ['合计', '=SUM(B1:B2)', '-'],
                    ]},
                  ),
                ]))),
              ),
            ),
          ),
        ),
      ));
      for (var i = 0; i < 30; i++) { await tester.pump(const Duration(milliseconds: 50)); }
      expect(tester.takeException(), isNull, reason: 'P02 layout ${v.name}');
      if (outDir != null && outDir.isNotEmpty) {
        Directory(outDir).createSync(recursive: true);
        await tester.runAsync(() async {
          final rb = bKey.currentContext!.findRenderObject() as RenderRepaintBoundary;
          final img = await rb.toImage(pixelRatio: 1.5);
          final data = await img.toByteData(format: ui.ImageByteFormat.png);
          if (data != null) File('$outDir/native-${v.name}.png').writeAsBytesSync(data.buffer.asUint8List());
          img.dispose();
        });
      }
    }
  });
}
