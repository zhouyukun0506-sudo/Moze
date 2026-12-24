import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/core/moze_bridge.dart';
import 'package:openmausbot_flutter/features/v060/context_folder.dart';
import 'package:openmausbot_flutter/features/v060/source_ref.dart';
import 'package:openmausbot_flutter/features/v070/action_schedule_700.dart';
import 'package:openmausbot_flutter/features/v070/assistant_store_700.dart';
import 'package:openmausbot_flutter/features/v070/delegation_voice_700.dart';
import 'package:openmausbot_flutter/features/v070/privacy_exclusions_080.dart';
import 'package:openmausbot_flutter/features/v070/privacy_revoke_events_080.dart';
import 'package:openmausbot_flutter/features/v070/project_context_080.dart';
import 'package:openmausbot_flutter/main.dart' show SearchPage;
import 'package:openmausbot_flutter/productivity_501.dart';
import 'package:openmausbot_flutter/workspace_scope.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Map<String, Object?> widgetState;
  late List<Map<String, Object?>> files;
  late List<Map<String, Object?>> messages;
  late List<String> searchQueries;
  late bool denyFiles;
  late bool denyMessages;

  setUp(() {
    widgetState = {};
    files = [];
    messages = [];
    searchQueries = [];
    denyFiles = false;
    denyMessages = false;
    MozeSearchSessionStore.clear();
    MozePrivacyExclusions.shared.resetForTest();
    MozeAssistant700Store.shared.resetForTest();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(mozeFrontendChannel, (call) async {
      final args = call.arguments is Map
          ? Map<String, Object?>.from(call.arguments as Map)
          : <String, Object?>{};
      switch (call.method) {
        case 'getWidgetState':
          final s = widgetState['${args['key']}'];
          return s == null
              ? <String, Object?>{}
              : jsonDecode(jsonEncode(s)) as Map<String, Object?>;
        case 'saveWidgetState':
          widgetState['${args['key']}'] =
              Map<String, Object?>.from(jsonDecode(jsonEncode(args['state'])) as Map);
          return null;
        case 'getActiveWorkspace':
          return {
            'mode': 'local',
            'id': null,
            'label': '本机 Mac',
            'workspaceEpoch': 1,
            'workspaceSwitching': false,
          };
        case 'searchMessages':
          if (denyMessages) {
            throw PlatformException(code: 'permission_denied', message: 'chat search denied');
          }
          final q = '${args['query'] ?? ''}';
          searchQueries.add(q);
          return messages
              .where((m) =>
                  '${m['title']}'.contains(q) || '${m['snippet']}'.contains(q))
              .toList();
        case 'getSurfaceSnapshot':
          if (denyFiles) {
            throw PlatformException(code: 'permission_denied', message: 'file search denied');
          }
          return {
            'loading': false,
            'error': null,
            'workspaceRoot': '/ws',
            'workspaceId': 'default',
            'fileOps': ['move'],
            'files': files,
            'trashedFiles': const [],
          };
        case 'mozeWorkbench':
          return {'tasks': const [], 'cursor': null};
      }
      return null;
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(mozeFrontendChannel, null);
    MozeSearchSessionStore.clear();
    MozePrivacyExclusions.shared.resetForTest();
    MozeAssistant700Store.shared.resetForTest();
  });

  bool hasText(WidgetTester t, String needle) => t
      .widgetList<Text>(find.byType(Text))
      .any((w) => (w.data ?? w.textSpan?.toPlainText() ?? '').contains(needle));

  Finder rowText(String title) => find.text(title, findRichText: true);

  Widget page() => MaterialApp(
        locale: const Locale('zh'),
        supportedLocales: const [Locale('en'), Locale('zh')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: SearchPage(
          bots: const [],
          threads: const [],
          onOpenChat: (_, __, {messageId, query}) async {},
        ),
      );

  Future<void> typeAndSearch(WidgetTester t, String fullSentence) async {
    await t.enterText(find.byType(EditableText).first, fullSentence);
    await t.pump(const Duration(milliseconds: 400));
    for (var i = 0; i < 25; i++) {
      await t.pump(const Duration(milliseconds: 60));
    }
    await t.pump();
  }

  testWidgets('real SearchPage accepts full sentence, filters cross-week, version and device after parsing', (t) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final tz = DateTime.now().timeZoneOffset.inMinutes;
    final range = mozeLastWeekRange(now, tz);
    final lastWeekEarly = range.$1 + 3600000;
    final lastWeekLate = range.$2 - 3600000;
    final thisWeek = range.$2 + 3600000;
    final prevWeek = range.$1 - 120000;
    files = [
      {'name': '报价 v2.pdf', 'path': '/ws/报价 v2.pdf', 'origin': 'Moze Mac', 'originKind': 'workspace', 'size': 100, 'modified': lastWeekEarly},
      {'name': '第2版 报价单.pdf', 'path': '/ws/第2版 报价单.pdf', 'origin': 'Moze Mac', 'originKind': 'workspace', 'size': 100, 'modified': lastWeekLate},
      {'name': '报价 v2 本周新版.pdf', 'path': '/ws/报价 v2 本周新版.pdf', 'origin': 'Moze Mac', 'originKind': 'workspace', 'size': 100, 'modified': thisWeek},
      {'name': '报价 v2 上上周.pdf', 'path': '/ws/报价 v2 上上周.pdf', 'origin': 'Moze Mac', 'originKind': 'workspace', 'size': 100, 'modified': prevWeek},
      {'name': '第一版报价.pdf', 'path': '/ws/第一版报价.pdf', 'origin': 'Moze Mac', 'originKind': 'workspace', 'size': 100, 'modified': lastWeekEarly},
      {'name': '报价 v20.pdf', 'path': '/ws/报价 v20.pdf', 'origin': 'Moze Mac', 'originKind': 'workspace', 'size': 100, 'modified': lastWeekEarly},
      {'name': '第三版报价.pdf', 'path': '/ws/第三版报价.pdf', 'origin': 'Moze Mac', 'originKind': 'workspace', 'size': 100, 'modified': lastWeekEarly},
      {'name': '报价 v2 说明书.pdf', 'path': '/ws/报价 v2 说明书.pdf', 'origin': 'Moze Mac', 'originKind': 'workspace', 'size': 100, 'modified': lastWeekEarly},
    ];

    await t.pumpWidget(page());
    await t.pump(const Duration(milliseconds: 100));
    const sentence = '上周 Mac 收到的第二版报价';
    await typeAndSearch(t, sentence);

    expect(rowText('报价 v2.pdf'), findsOneWidget, reason: 'full sentence must find last-week v2 quote');
    expect(rowText('第2版 报价单.pdf'), findsOneWidget, reason: 'week-end boundary belongs to last week and v2 variant matches');
    expect(rowText('报价 v2 本周新版.pdf'), findsNothing, reason: 'this-week file outside last week');
    expect(rowText('报价 v2 上上周.pdf'), findsNothing, reason: 'previous-previous week cross-week exclusion');
    expect(rowText('第一版报价.pdf'), findsNothing, reason: 'wrong version v1');
    expect(rowText('报价 v20.pdf'), findsNothing, reason: 'v20 must never match v2');
    expect(rowText('第三版报价.pdf'), findsNothing, reason: 'wrong version v3');
    expect(t.takeException(), isNull);
  });

  testWidgets('revocation via real context-store event updates index, search UI and outbound context, survives restart; no-permission handled', (t) async {
    const secret = '绝密报价明细一百二十元';
    final folders = MozeContextFolderStore.shared;
    final added = folders.addItem(
      workspace: 'local',
      kind: MozeContextItemKind.excerpt,
      title: 't-revoked 报价摘录',
      content: secret,
      source: MozeSourceRef(workspace: 'local', threadId: 't-revoked', botId: 'bot1', contentDigest: mozeSha256Hex(secret)),
    );
    await folders.ensureLoaded('local');
    await t.pump();
    final folder = folders.foldersFor('local').single;
    final item = added.item;

    files = [
      {'name': '合同.txt', 'path': '/ws/docs/合同.txt', 'origin': 'Moze', 'originKind': 'workspace', 'size': 10, 'modified': DateTime.now().millisecondsSinceEpoch},
    ];
    messages = [
      {'botId': 'bot1', 'threadId': 't-revoked', 'messageId': 'm1', 'title': 't-revoked 报价记录', 'snippet': '$secret 聊天片段'},
      {'botId': 'bot1', 'threadId': 't-normal', 'messageId': 'm2', 'title': '普通报价周报', 'snippet': '公开报价进展'},
    ];

    await t.pumpWidget(page());
    await t.pump(const Duration(milliseconds: 100));
    await typeAndSearch(t, '报价');
    expect(rowText('t-revoked 报价记录'), findsOneWidget, reason: 'before revoke row visible');

    // Item-level live re-verification wipes only that item's cached text.
    folders.updateItemVerification(
      workspace: 'local',
      folderId: folder.id,
      itemId: item.id,
      accessState: MozeSourceAccessState.revoked,
    );
    await t.pump(const Duration(milliseconds: 100));
    final storedItem = folders.foldersFor('local').single.items
        .firstWhere((i) => i.id == item.id);
    expect(storedItem.content.contains(secret), isFalse);
    expect(storedItem.isSendable, isFalse);

    // Real thread-level access revocation event via native event entry point.
    await handleMozePrivacyRevocationEvent(const MethodCall('chatAccessRevoked', {
      'threadId': 't-revoked', 'workspace': 'local', 'reason': '会话权限已撤销',
    }));
    await t.pump(const Duration(milliseconds: 100));
    await t.pump(const Duration(milliseconds: 100));

    expect(MozePrivacyExclusions.shared.isRevokedThread('t-revoked'), isTrue,
        reason: 'thread revocation event must feed shared privacy index exclusions');

    // Outbound context excludes revoked content.
    final preview = folders.buildSendPreview(
        workspace: 'local', folderId: folder.id, recipientAssistant: 'bot1', recipientModelOrUnknown: null);
    final outbound = folders.buildOutboundContextText(preview);
    expect(outbound.contains(secret), isFalse);
    expect(folders.buildOutboundContextText(preview).contains('绝密'), isFalse);

    // Search UI and live index drop revoked thread hits.
    expect(rowText('t-revoked 报价记录'), findsNothing, reason: 'open SearchPage must drop revoked hit on event');
    final ticket = WorkspaceScope.parse({'mode': 'local', 'id': null, 'workspaceEpoch': 1})!;
    final live = await mozeSearchProjectUnified('报价', ticket, () => true);
    expect(live.hits.every((h) => h['threadId'] != 't-revoked'), isTrue);

    // Restart simulation: fresh shared privacy instance state reloaded from persistence.
    MozePrivacyExclusions.shared.resetForTest();
    await MozePrivacyExclusions.shared.ensureLoaded();
    expect(MozePrivacyExclusions.shared.isRevokedThread('t-revoked'), isTrue,
        reason: 'revocation must survive restart');
    final afterRestart = await mozeSearchProjectUnified('报价', ticket, () => true);
    expect(afterRestart.hits.every((h) => h['threadId'] != 't-revoked'), isTrue);

    // Revoked directory root also excluded from search hits even if snapshot still returns it.
    await mozeRevokeSourceEverywhere(
      privacy: MozePrivacyExclusions.shared, folders: folders, workspace: 'local',
      rootPath: '/ws/docs', reason: '目录授权已撤销',
    );
    final rootRevoked = await mozeSearchWorkspace('合同', ticket, () => true);
    expect(rootRevoked.hits.where((h) => h['kind'] == 'file'), isEmpty);

    // Permission denied sources surface issue and no leaked data, no crash.
    denyFiles = true;
    denyMessages = true;
    await typeAndSearch(t, '报价');
    expect(hasText(t, secret), isFalse);
    expect(t.takeException(), isNull);
  });
}
