import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/core/moze_bridge.dart';
import 'package:openmausbot_flutter/main.dart' show FlutterChatPage, HomeShell;
import 'package:openmausbot_flutter/workspace_switch.dart';

class _WiringHost {
  Map<String, Object?> widgets = <String, Object?>{};
  final List<MethodCall> calls = <MethodCall>[];
  final List<String> saveKeys = <String>[];
  Map<String, Object?> localData = <String, Object?>{
    'conversations': ['Local chat'],
    'drafts': {'bot-1:t-1': 'draft stays'},
    'files': ['report.pdf'],
    'tasks': ['task-1'],
  };

  Iterable<String> get methods => calls.map((call) => call.method);

  Future<Object?> handle(MethodCall call) async {
    calls.add(call);
    final args = call.arguments is Map
        ? Map<String, Object?>.from(call.arguments as Map)
        : const <String, Object?>{};
    switch (call.method) {
      case 'getLaunchTarget':
        return {'showWelcome': false};
      case 'getActiveWorkspace':
        return {'mode': 'local'};
      case 'getHomeSnapshot':
        return {
          'activeWorkspace': {'mode': 'local'},
          'running': true,
          'bots': [
            {'id': 'bot-1', 'name': 'Assistant', 'threadId': 't-1'}
          ],
          'threads': [
            {
              'threadId': 't-1',
              'title': 'Yesterday failed run',
              'botId': 'bot-1'
            }
          ],
        };
      case 'getSurfaceSnapshot':
        return {
          'activeWorkspace': {'mode': 'local'},
          'needsYou': [],
          'activity': [],
          'conversations': [],
          'unreadCount': 0,
        };
      case 'getComputerConnections':
        return const <Object?>[];
      case 'getPrimaryCore':
        return null;
      case 'mozeWorkbench':
        return const <String, Object?>{};
      case 'getWidgetState':
        final raw = widgets['${args['key']}'];
        return raw == null
            ? null
            : jsonDecode(jsonEncode(raw)) as Map<String, Object?>;
      case 'saveWidgetState':
        final key = '${args['key']}';
        saveKeys.add(key);
        widgets[key] = jsonDecode(jsonEncode(args['state'])) as Object?;
        return null;
      case 'getChatSnapshot':
        return {
          'ownerName': 'Scout',
          'botId': 'bot-1',
          'groupId': '',
          'threadId': args['threadId'] ?? 't-1',
          'threads': [
            {'threadId': 't-1', 'title': 'Yesterday failed run'}
          ],
          'messages': [
            for (var i = 1; i <= 24; i++)
              {
                'id': 'm-$i',
                'role': 'bot',
                'kind': 'text',
                'text': i == 8
                    ? 'ANCHOR_M8 resumed message'
                    : 'row $i conversation content',
              }
          ],
          'busy': false,
        };
      case 'getChatDraft':
        return '';
      case 'getChatAttachmentsDraft':
        return const <Object?>[];
      case 'loadChatMessages':
        return {'messages': <Object?>[], 'hasMore': false};
      default:
        return null;
    }
  }
}

Future<void> _flush(WidgetTester tester, {int frames = 16}) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _mountHome(WidgetTester tester, _WiringHost host) async {
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(mozeFrontendChannel, host.handle);
  addTearDown(() {
    messenger.setMockMethodCallHandler(mozeFrontendChannel, null);
    MozeSnapshotCache.shared.clearAll();
  });
  await tester.binding.setSurfaceSize(const Size(390, 840));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(MaterialApp(
    home: HomeShell(
      onThemeChanged: (_) {},
      appearanceMode: 'dark',
      language: 'en',
      onLanguageChanged: (_) {},
    ),
  ));
  await _flush(tester);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _WiringHost host;

  setUp(() {
    host = _WiringHost();
    MozeWorkspaceResumeStore.resetForTesting();
  });

  tearDown(() {
    MozeSnapshotCache.shared.clearAll();
  });

  testWidgets(
      'HomeShell cold start restores the saved reading scene once and saves the scene on leave without sending',
      (tester) async {
    final store = MozeWorkspaceResumeStore.forWorkspace('local');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(mozeFrontendChannel, host.handle);
    addTearDown(
        () => messenger.setMockMethodCallHandler(mozeFrontendChannel, null));
    final seeded = await store.tryRemember(
      botId: 'bot-1',
      groupId: '',
      threadId: 't-1',
      messageId: 'm-8',
      fraction: 0.4,
      now: DateTime.now(),
    );
    expect(seeded, isTrue);
    await _mountHome(tester, host);
    expect(tester.takeException(), isNull);
    final page = tester.widget<FlutterChatPage>(find.byType(FlutterChatPage));
    expect(page.botId, 'bot-1');
    expect(page.threadId, 't-1');
    expect(page.initialReadingAnchor, 'm-8');
    expect(page.initialReadingFraction, 0.4);
    // The restored chat stays open, lands on the anchor and never sends.
    expect(find.textContaining('ANCHOR_M8'), findsOneWidget);
    expect(host.methods.where((m) => m == 'sendChatMessage'), isEmpty);
    expect(host.methods.where((m) => m == 'saveChatDraft'), isEmpty);
    // Leaving the chat persists the scene through the real HomeShell hook.
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    await _flush(tester, frames: 8);
    expect(host.saveKeys, contains(store.storageKey));
    final saved = host.widgets[store.storageKey] as Map<String, Object?>?;
    final entry = saved?['entry'] as Map<String, Object?>?;
    expect(entry, isNotNull);
    expect(entry!['threadId'], 't-1');
    expect(entry['botId'], 'bot-1');
    expect(entry['messageId'], isNotNull);
    expect(host.localData['drafts'], {'bot-1:t-1': 'draft stays'});
  });

  testWidgets(
      'workspace switch panel shows Continue last reading and clear removes only the reading position',
      (tester) async {
    final store = MozeWorkspaceResumeStore.forWorkspace('local');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(mozeFrontendChannel, host.handle);
    addTearDown(
        () => messenger.setMockMethodCallHandler(mozeFrontendChannel, null));
    expect(
        await store.tryRemember(
          botId: 'bot-1',
          groupId: '',
          threadId: 't-1',
          messageId: 'm-8',
          fraction: 0.4,
          now: DateTime.now(),
        ),
        isTrue);
    final localBefore = jsonEncode(host.localData);
    await _mountHome(tester, host);
    expect(tester.takeException(), isNull);
    // Cold start restore already ran once in this isolate: a remounted shell
    // does not yank the person into another chat.
    expect(find.byType(FlutterChatPage), findsNothing);
    await tester.tap(find.byKey(const ValueKey('workspace-switcher')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const ValueKey('workspace-resume-card')), findsOneWidget);
    expect(find.text('Continue last reading'), findsOneWidget);
    expect(find.text('Yesterday failed run'), findsWidgets);
    final savesBefore = host.saveKeys.length;
    await tester.tap(find.byKey(const ValueKey('workspace-resume-clear')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('workspace-resume-card')), findsNothing);
    expect(store.cachedEntry, isNull);
    final saved = host.widgets[store.storageKey] as Map<String, Object?>?;
    expect(saved?['entry'], isNull);
    expect(host.saveKeys.length, greaterThan(savesBefore));
    // Clearing only touched the resume widget state: conversations, drafts,
    // files and tasks are untouched and nothing was sent or approved.
    expect(jsonEncode(host.localData), localBefore);
    expect(host.methods.where((m) => m == 'sendChatMessage'), isEmpty);
    expect(host.methods.where((m) => m == 'saveChatDraft'), isEmpty);
    expect(host.methods.where((m) => m.toLowerCase().contains('approve')),
        isEmpty);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });
}
