import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:openmausbot_flutter/local_llm_page.dart';
import 'package:openmausbot_flutter/widgets/chat_ui_components.dart';

void main() {
  const frontend = MethodChannel('com.openmausbot.android/frontend');
  const board = MethodChannel('com.openmausbot.android/moze-board');

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(frontend, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(board, null);
  });

  testWidgets('LocalLlmPage renders model status, toggles engine, switches mode, and runs live humanize test',
      (tester) async {
    final frontendCalls = <String>[];
    final boardCalls = <(String, Object?)>[];
    var engineReady = false;
    var mode = 'both';
    var delegateTasks = true;
    var workerInstanceId = '';
    Map? consent;

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(frontend, (call) async {
      frontendCalls.add(call.method);
      switch (call.method) {
        case 'getActiveWorkspace':
          return {'mode': 'local', 'label': 'Phone'};
        case 'localLlmStart':
          engineReady = true;
          return {
            'supported': true,
            'state': 'ready',
            'activeModelPath': '/sdcard/Android/data/app.moze.android/files/models/human-friend-q35-4b-Q4_K_M.gguf',
            'activeModelName': 'human-friend-q35-4b-Q4_K_M.gguf',
            'rssMb': 2680,
            'models': [
              {
                'path': '/sdcard/Android/data/app.moze.android/files/models/human-friend-q35-4b-Q4_K_M.gguf',
                'name': 'human-friend-q35-4b-Q4_K_M.gguf',
                'sizeGb': 2.51,
                'location': 'app_external',
                'deletable': true,
              }
            ],
          };
        case 'localLlmStop':
          engineReady = false;
          return {'supported': true, 'state': 'stopped', 'models': []};
        case 'localLlmStatus':
        default:
          return {
            'supported': true,
            'state': engineReady ? 'ready' : 'stopped',
            'activeModelPath': '/sdcard/Android/data/app.moze.android/files/models/human-friend-q35-4b-Q4_K_M.gguf',
            'activeModelName': 'human-friend-q35-4b-Q4_K_M.gguf',
            'models': [
              {
                'path': '/sdcard/Android/data/app.moze.android/files/models/human-friend-q35-4b-Q4_K_M.gguf',
                'name': 'human-friend-q35-4b-Q4_K_M.gguf',
                'sizeGb': 2.51,
                'location': 'app_external',
                'deletable': true,
              }
            ],
          };
      }
    });

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(board, (call) async {
      boardCalls.add((call.method, call.arguments));
      switch (call.method) {
        case 'localLlmConfig':
          return {
            'config': {
              'mode': mode,
              'endpoint': 'http://127.0.0.1:8891/v1',
              'model': 'human-friend-q35-4b',
              'autoHumanize': true,
              'preserveCodeAndLinks': true,
              'streamHumanize': true,
              'ctxSize': 8192,
              'humanizerContextTurns': 6,
              'delegateTasks': delegateTasks,
              'workerInstanceId': workerInstanceId,
              'workerModel': '',
              'workerConsent': consent,
            },
            'health': {'reachable': engineReady, 'status': engineReady ? 'ok' : 'offline', 'models': []},
            'autoWorker': {'instanceId': 'codex', 'model': 'gpt-6.2-sol'},
            'worker': delegateTasks
                ? {
                    'instanceId': workerInstanceId.isEmpty ? 'codex' : workerInstanceId,
                    'model': workerInstanceId == 'opencodeGo' ? 'opencode-go/deepseek-v4.1-flash' : 'gpt-6.2-sol',
                    'displayName': workerInstanceId == 'opencodeGo' ? 'OpenCode Go' : 'Codex',
                  }
                : null,
            'availableWorkers': [
              {'instanceId': 'codex', 'displayName': 'Codex', 'defaultModel': 'gpt-6.2-sol'},
              {'instanceId': 'opencodeGo', 'displayName': 'OpenCode Go', 'defaultModel': 'opencode-go/deepseek-v4.1-flash'},
            ],
          };
        case 'localLlmSaveConfig':
          final payload = (call.arguments as Map)['payload'] as Map;
          if (payload.containsKey('delegateTasks')) consent = payload['workerConsent'] as Map?;
          if (payload['mode'] is String) mode = payload['mode'] as String;
          if (payload['delegateTasks'] is bool) delegateTasks = payload['delegateTasks'] as bool;
          if (payload['workerInstanceId'] is String) workerInstanceId = payload['workerInstanceId'] as String;
          return {
            'config': {
              'mode': mode,
              'endpoint': 'http://127.0.0.1:8891/v1',
              'model': 'human-friend-q35-4b',
              'autoHumanize': true,
              'preserveCodeAndLinks': true,
              'streamHumanize': true,
              'ctxSize': payload['ctxSize'] ?? 8192,
              'humanizerContextTurns': payload['humanizerContextTurns'] ?? 6,
              'delegateTasks': delegateTasks,
              'workerInstanceId': workerInstanceId,
              'workerModel': '',
              'workerConsent': consent,
            },
            'health': {'reachable': engineReady, 'status': engineReady ? 'ok' : 'offline', 'models': []},
            'autoWorker': {'instanceId': 'codex', 'model': 'gpt-6.2-sol'},
            'worker': delegateTasks
                ? {
                    'instanceId': workerInstanceId.isEmpty ? 'codex' : workerInstanceId,
                    'model': workerInstanceId == 'opencodeGo' ? 'opencode-go/deepseek-v4.1-flash' : 'gpt-6.2-sol',
                    'displayName': workerInstanceId == 'opencodeGo' ? 'OpenCode Go' : 'Codex',
                  }
                : null,
            'availableWorkers': [
              {'instanceId': 'codex', 'displayName': 'Codex', 'defaultModel': 'gpt-6.2-sol'},
              {'instanceId': 'opencodeGo', 'displayName': 'OpenCode Go', 'defaultModel': 'opencode-go/deepseek-v4.1-flash'},
            ],
          };
        case 'localLlmHumanize':
          return {
            'text': '别太折腾了，先看看端口有没有被占，文档放这儿了 https://example.com/docs',
            'originalText': '...',
            'model': 'human-friend-q35-4b',
            'elapsedMs': 412,
            'tokensPerSecond': 15.8,
          };
      }
      return null;
    });

    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('zh'),
        supportedLocales: const [Locale('en'), Locale('zh')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: const LocalLlmPage(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('human-friend-q35-4b-Q4_K_M.gguf'), findsWidgets);
    expect(find.text('未启动'), findsOneWidget);

    await tester.tap(find.text('启动模型'));
    await tester.pumpAndSettle();
    expect(frontendCalls, contains('localLlmStart'));
    expect(find.text('已就绪'), findsOneWidget);

    final openCodeChip = find.text('只用 OpenCode Go');
    await tester.scrollUntilVisible(
      openCodeChip,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(openCodeChip);
    await tester.pumpAndSettle();
    await tester.tap(openCodeChip);
    await tester.pumpAndSettle();
    expect(find.textContaining('可能产生费用'), findsOneWidget);
    expect(find.textContaining('opencode-go/deepseek-v4.1-flash'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(workerInstanceId, '');
    expect(consent, isNull);
    await tester.tap(openCodeChip);
    await tester.pumpAndSettle();
    await tester.tap(find.text('允许'));
    await tester.pumpAndSettle();
    expect(workerInstanceId, 'opencodeGo');
    expect(consent, {'instanceId': 'opencodeGo', 'model': 'opencode-go/deepseek-v4.1-flash'});
    expect(find.textContaining('已授权：opencodeGo'), findsOneWidget);
    await tester.ensureVisible(find.text('仅本机'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('仅本机'));
    await tester.pumpAndSettle();
    expect(delegateTasks, isFalse);
    expect(consent, isNull);
    await tester.tap(find.text('允许自动选择'));
    await tester.pumpAndSettle();
    expect(find.textContaining('codex · gpt-6.2-sol'), findsOneWidget);
    await tester.tap(find.text('允许'));
    await tester.pumpAndSettle();
    expect(delegateTasks, isTrue);
    expect(workerInstanceId, '');
    expect(consent, {'instanceId': 'codex', 'model': 'gpt-6.2-sol'});

    final humanizerOnlyBtn = find.text('仅辅助');
    await tester.scrollUntilVisible(
      humanizerOnlyBtn,
      -250,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(humanizerOnlyBtn);
    await tester.pumpAndSettle();
    await tester.tap(humanizerOnlyBtn);
    await tester.pumpAndSettle();
    expect(mode, 'humanizer');

    final testButton = find.text('转成人话');
    await tester.scrollUntilVisible(
      testButton,
      250,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(testButton);
    await tester.pumpAndSettle();
    await tester.tap(testButton);
    await tester.pumpAndSettle();
    final outputText = find.textContaining('别太折腾了');
    await tester.scrollUntilVisible(
      outputText,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(outputText);
    expect(outputText, findsOneWidget);
    expect(find.text('15.8 tok/s · 412ms'), findsOneWidget);
  });

  testWidgets('ChatMessageActionRow supports 1-tap humanize and toggling original text',
      (tester) async {
    var humanizedClicks = 0;
    var toggleClicks = 0;

    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('zh'),
        supportedLocales: const [Locale('en'), Locale('zh')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: Scaffold(
          body: ChatMessageActionRow(
            text: '改写后的人话',
            onReply: () {},
            onHumanize: () => humanizedClicks++,
            isHumanized: true,
            showingOriginal: false,
            onToggleOriginal: () => toggleClicks++,
          ),
        ),
      ),
    );

    expect(find.text('再说人话'), findsOneWidget);
    expect(find.text('看原文'), findsOneWidget);

    await tester.tap(find.text('再说人话'));
    await tester.tap(find.text('看原文'));
    await tester.pump();
    expect(humanizedClicks, 1);
    expect(toggleClicks, 1);
  });
}
