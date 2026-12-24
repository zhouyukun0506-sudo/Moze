import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/core/moze_bridge.dart';
import 'package:openmausbot_flutter/features/iui/iui_card.dart';
import 'package:openmausbot_flutter/features/iui/iui_tokens.dart';
import 'package:openmausbot_flutter/features/v070/assistant_store_700.dart';
import 'package:openmausbot_flutter/features/v070/followup_watch_700.dart';
import 'package:openmausbot_flutter/features/v070/v070_assistant_page.dart';
import 'package:openmausbot_flutter/main.dart' show FlutterChatPage, WorkbenchPage, MozeQualityControlsPage;
import 'package:openmausbot_flutter/widgets/moze_theme.dart';

Future<void> _loadFonts(WidgetTester t) async {
  await t.runAsync(() async {
    final notoData = await rootBundle.load('assets/fonts/NotoSansSC-Variable.ttf');
    for (final family in ['NotoSansSC', 'Roboto', '.SF Pro Text', 'sans-serif', 'PingFang SC', 'GoogleSans']) {
      final loader = FontLoader(family)..addFont(Future.value(ByteData.sublistView(notoData)));
      await loader.load();
    }
    final flutterRoot = Platform.environment['FLUTTER_ROOT'] ?? '';
    final iconFile = File('$flutterRoot/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf');
    if (iconFile.existsSync()) {
      final loader = FontLoader('MaterialIcons')
        ..addFont(Future.value(ByteData.sublistView(iconFile.readAsBytesSync())));
      await loader.load();
    }
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('capture real chat, assistant home, file review and task detail on phone and macOS', (t) async {
    final outDir = Platform.environment['MOZE_UI_EXPORT'] ?? '';
    final ws = Directory.systemTemp.createTempSync('moze-ui800-ws-');
    addTearDown(() => ws.deleteSync(recursive: true));
    Directory('${ws.path}/inbox').createSync(recursive: true);
    final srcFile = File('${ws.path}/inbox/A.txt')..writeAsStringSync('原始合同条款第一段');
    final st = srcFile.statSync();
    final widgetState = <String, Map<String, Object?>>{};

    final iuiMarkdown = [
      '先看结论：按每周 3 次训练，预计 8 周完成目标；下方可直接调整频率看变化。',
      '',
      '```intelligence-ui',
      jsonEncode({
        'schemaVersion': 2, 'kind': 'answer', 'provenance': 'estimated', 'fallback': '每周 3 次训练方案',
        'blocks': [
          {'kind': 'text', 'text': '把解释、控制和结果放在同一段阅读流里：'},
          {'kind': 'range', 'id': 'freq', 'label': '每周次数', 'min': 1, 'max': 7, 'value': 3},
          {'kind': 'result', 'label': '每周总时长', 'expr': 'freq*40', 'unit': ' 分钟'},
          {'kind': 'check', 'id': 'warm', 'label': '训练前热身 10 分钟'},
        ],
      }),
      '```',
    ].join('\n');

    final messages = <Map<String, Object?>>[
      {'id': 'u1', 'role': 'user', 'kind': 'text', 'text': '帮我安排一个可执行的 8 周训练计划，不要每次都弹一堆卡片。'},
      for (var i = 0; i < 5; i++)
        {'id': 'm$i', 'role': i.isEven ? 'user' : 'assistant', 'kind': 'text', 'text': '连续阅读正文段落 ${i + 1}：训练动作保持清晰自然，不与周围卡片抢层级。'},
      {'id': 'a1', 'role': 'assistant', 'kind': 'text', 'text': iuiMarkdown},
    ];

    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(mozeFrontendChannel, (call) async {
      final args = call.arguments is Map ? Map<String, Object?>.from(call.arguments as Map) : <String, Object?>{};
      switch (call.method) {
        case 'getActiveWorkspace':
          return {'mode': 'local', 'id': null, 'workspaceEpoch': 1, 'workspaceSwitching': false, 'label': '本机'};
        case 'getChatSnapshot':
          return {
            'ownerName': 'Moze 助理', 'engine': 'Local', 'botId': 'bot-1', 'threadId': 't-1',
            'threads': [
              {'threadId': 't-1', 'title': '训练计划'},
              {'threadId': 't-2', 'title': '周五合同审阅'},
            ],
            'messages': messages, 'showToolCalls': false, 'busy': false,
          };
        case 'getChatAttachmentsDraft':
          return [];
        case 'getChatDraft':
          return '';
        case 'getLaunchTarget':
          return {'showWelcome': false};
        case 'getHomeSnapshot':
          return {'activeWorkspace': {'mode': 'local', 'id': null}, 'running': true, 'threads': const [], 'bots': const []};
        case 'getComputerConnections':
          return [{'id': 'mac-1', 'label': '书房 Mac', 'online': false}];
        case 'getSurfaceSnapshot':
          return {
            'workspaceRoot': ws.path, 'workspaceEpoch': 1, 'workspaceId': 'default',
            'fileActionProtocol': 1, 'fileOps': ['move', 'copy', 'actionLedger'],
            'files': [
              {'path': srcFile.path, 'name': 'A.txt', 'originKind': 'workspace', 'origin': 'Moze', 'size': st.size, 'modified': st.modified.millisecondsSinceEpoch},
            ],
            'trashedFiles': const [], 'error': null,
          };
        case 'readFilePreview':
          final f = File('${args['path']}');
          return f.existsSync() ? f.readAsStringSync() : null;
        case 'getWidgetState':
          return widgetState['${args['key']}'] ?? <String, Object?>{};
        case 'saveWidgetState':
          widgetState['${args['key']}'] = Map<String, Object?>.from(jsonDecode(jsonEncode(args['state'])) as Map);
          return null;
        case 'v070ReminderPermission':
          return {'ok': true, 'granted': true};
        case 'v070SyncReminders':
          return {'ok': true, 'granted': true};
        case 'mozeWorkbench':
          final action = '${args['action'] ?? ''}';
          if (action == 'detail' || action == 'detailEvents') {
            return {
              'botId': 'bot-1', 'threadId': 't-1', 'title': '整理季度报价材料', 'botName': 'Moze',
              'status': 'failed', 'model': 'kimi-local-test',
              'runs': [
                {
                  'id': 'turn-A', 'turnId': 'turn-A', 'status': 'failed', 'latest': true,
                  'failedStep': {'index': 1, 'id': 's2', 'label': '核对报价版本', 'state': 'failed'},
                  'lastSuccessfulStep': {'index': 0, 'id': 's1', 'label': '读取报价文件', 'state': 'done'},
                  'steps': const [],
                  'usage': {'input': 3200, 'output': 800, 'costUsd': 0.14, 'cachedTokens': 1200},
                },
              ],
              'events': [
                {'id': 'e1', 'at': DateTime.now().millisecondsSinceEpoch - 60000, 'role': 'user', 'kind': 'text', 'text': '整理报价'},
                {'id': 'e2', 'at': DateTime.now().millisecondsSinceEpoch - 10000, 'role': 'bot', 'kind': 'text', 'text': '已读取两份报价，等待核对版本。'},
              ],
              'lastEvent': 'e2', 'busy': false, 'earlier': false, 'runsEarlier': false, 'revision': 1,
              'usage': {'input': 3200, 'output': 800, 'costUsd': 0.14, 'cachedTokens': 1200},
              'resume': {'expectedActiveLeafId': 'e2', 'expectedApprovalMode': 'ask', 'sendId': 'send-1'},
            };
          }
          if (action == 'taskPulse') return {'pulse': 'p', 'now': DateTime.now().millisecondsSinceEpoch};
          if (action == 'notes') return {'notes': const [], 'revision': 1};
          final task = {
            'botId': 'bot-1', 'botName': 'Moze', 'threadId': 't-1',
            'title': '整理季度报价材料', 'status': 'failed', 'model': 'kimi-local-test',
            'step': '核对报价版本', 'projectId': 'p',
            'updated': DateTime.now().millisecondsSinceEpoch - 30000,
          };
          return {
            'revision': 1,
            'bots': [
              {
                'id': 'bot-1', 'name': 'Moze',
                'projects': [{'id': 'p', 'name': '季度报价'}],
                'tasks': [task],
              },
            ],
            'tasks': [task],
            'notices': const [], 'reviews': const [], 'related': const [], 'cursor': null, 'total': 1,
          };
      }
      return null;
    });
    final evChannel = MethodChannel('com.openmausbot.android/frontend/chat-events');
    final v070EvChannel = MethodChannel('com.openmausbot.android/frontend/v070-events');
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(evChannel, (_) async => null);
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(v070EvChannel, (_) async => null);
    addTearDown(() {
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(evChannel, null);
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(v070EvChannel, null);
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(mozeFrontendChannel, null);
      debugDefaultTargetPlatformOverride = null;
    });
    await _loadFonts(t);

    final now = DateTime.now().millisecondsSinceEpoch;
    final store = MozeAssistant700Store.shared;
    store.resetForTest();
    await store.ensureLoaded('local', force: true);
    await store.upsertCase('local', MozeFollowUpCase(
      id: 'case-demo-1', workspace: 'local', category: MozeFollowUpCategory.oweThem,
      title: '确认合同 v2 报价页码', deliverable: '客户签回确认页', dueAtMs: now + 3600000 * 5,
      createdAtMs: now - 1800000, status: MozeFollowUpStatus.active,
    ));
    await store.upsertCase('local', MozeFollowUpCase(
      id: 'case-demo-2', workspace: 'local', category: MozeFollowUpCategory.waitingThem,
      title: '等供应商回复交期', deliverable: '物流单号', dueAtMs: now + 3600000 * 20,
      createdAtMs: now - 3600000, status: MozeFollowUpStatus.active, counterpartName: '李经理',
    ));
    await store.updateAssistantSettings('local', {'proactiveDailyCap': 5});

    final configs = [
      ('phone-390-light', 390.0, 1.0, Brightness.light, TargetPlatform.android, 844.0),
      ('phone-320-dark-large', 320.0, 1.35, Brightness.dark, TargetPlatform.android, 1100.0),
      ('mac-1200-light', 1200.0, 1.0, Brightness.light, TargetPlatform.macOS, 1000.0),
      ('mac-1200-dark', 1200.0, 1.0, Brightness.dark, TargetPlatform.macOS, 1000.0),
    ];
    for (final cfg in configs) {
      debugDefaultTargetPlatformOverride = cfg.$5;
      t.view.devicePixelRatio = 1.0;
      t.view.physicalSize = Size(cfg.$2, cfg.$6);
      final platform = cfg.$5;
      final pages = <String, Widget>{
        'chat': FlutterChatPage(threadId: 't-1', botId: 'bot-1'),
        'assistant': MozeV070AssistantPage(workspaceScope: 'local'),
        'file-review': Padding(
          padding: const EdgeInsets.all(12),
          child: SingleChildScrollView(
            child: FlutterIuiCard(
              messageId: 'm-review', cardIndex: 0, stateScope: 'local|b||t', persistState: true,
              allowFileActions: false,
              root: const {
                'kind': 'doc-review', 'path': 'inbox/A.txt',
                'edits': [
                  {'section': '价格条款', 'before': '单价 100 元，含税', 'after': '单价 95 元，含税并含运费'},
                  {'section': '交付日期', 'before': '周五交付', 'after': '下周一 12:00 前交付'},
                ],
              },
              rev: 0, onPress: (_, __) async {}, onPrompt: (_) {},
            ),
          ),
        ),
        'task-detail': WorkbenchPage(
          active: true,
          onChat: (_, __) async {}, onRoute: (_) async {}, onTemplate: (_) async {},
        ),
      };
      for (final entry in pages.entries) {
        final capKey = GlobalKey();
        await t.pumpWidget(MaterialApp(
          key: ValueKey('${cfg.$1}-${entry.key}'),
          theme: buildMozeTheme(cfg.$4, amoled: false, platform: platform),
          locale: const Locale('zh'),
          supportedLocales: const [Locale('en'), Locale('zh')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          builder: (ctx, child) => MediaQuery(
            data: MediaQuery.of(ctx).copyWith(
              size: Size(cfg.$2, cfg.$6),
              textScaler: TextScaler.linear(cfg.$3),
            ),
            child: ColoredBox(
              color: Theme.of(ctx).scaffoldBackgroundColor,
              child: RepaintBoundary(key: capKey, child: child!),
            ),
          ),
          home: Scaffold(body: entry.value),
        ));
        for (var i = 0; i < 30; i++) { await t.pump(const Duration(milliseconds: 60)); }
        expect(t.takeException(), isNull, reason: '${cfg.$1} ${entry.key} must render without layout exceptions');
        if (entry.key == 'chat') {
          expect(find.byType(IuiQuietSlider), findsWidgets, reason: 'real chat renders model v2 intelligence-ui blocks inline');
        }
        if (entry.key == 'task-detail') {
          await t.tap(find.text('整理季度报价材料'));
          for (var i = 0; i < 30; i++) { await t.pump(const Duration(milliseconds: 60)); }
          expect(t.takeException(), isNull, reason: '${cfg.$1} task detail must open without layout exceptions');
          for (var i = 0; i < 5 && find.textContaining('开销明细').evaluate().isEmpty; i++) {
            final list = find.byKey(const PageStorageKey('task-detail-content'));
            if (list.evaluate().isNotEmpty) {
              await t.drag(list, const Offset(0, -600));
            } else {
              await t.drag(find.byType(CustomScrollView).last, const Offset(0, -600));
            }
            for (var j = 0; j < 10; j++) { await t.pump(const Duration(milliseconds: 60)); }
          }
          expect(t.takeException(), isNull, reason: '${cfg.$1} task detail scroll must not throw');
          expect(find.textContaining('开销明细'), findsWidgets, reason: '${cfg.$1} task detail shows real cost breakdown');
        }
        if (outDir.isNotEmpty) {
        Directory(outDir).createSync(recursive: true);
        await t.runAsync(() async {
          final rb = capKey.currentContext!.findRenderObject() as RenderRepaintBoundary;
          final img = await rb.toImage(pixelRatio: 1.0);
          final data = await img.toByteData(format: ui.ImageByteFormat.png);
          if (data != null) {
            File('$outDir/${entry.key}-${cfg.$1}.png').writeAsBytesSync(data.buffer.asUint8List());
          }
          img.dispose();
        });
        }
        await t.pumpWidget(const SizedBox.shrink());
        await t.pump(const Duration(milliseconds: 100));
      }
    }
    debugDefaultTargetPlatformOverride = null;
  });
}
