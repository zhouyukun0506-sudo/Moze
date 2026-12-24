import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmausbot_flutter/core/moze_bridge.dart';
import 'package:openmausbot_flutter/features/v060/context_folder.dart';
import 'package:openmausbot_flutter/features/v060/source_ref.dart';
import 'package:openmausbot_flutter/features/v070/privacy_exclusions_080.dart';
import 'package:openmausbot_flutter/features/v070/privacy_revoke_events_080.dart';
import 'package:openmausbot_flutter/features/v070/project_context_080.dart';
import 'package:openmausbot_flutter/productivity_501.dart';
import 'package:openmausbot_flutter/workspace_scope.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('query parser extracts time range, device hint and version core retrieval terms before candidate search', () {
    final now = DateTime.utc(2026, 12, 23, 4, 0).millisecondsSinceEpoch;
    final range = mozeLastWeekRange(now, 480);
    final plan = mozeParseSearchQuery('上周 Mac 收到的第二版报价', nowMs: now, tzOffsetMinutes: 480);
    expect(plan.fromMs, range.$1);
    expect(plan.toMs, range.$2);
    expect(plan.deviceHint, 'mac');
    expect(plan.retrievalKeywords, contains('报价'));
    expect(plan.retrievalKeywords, isNot(contains('上周 Mac 收到的第二版报价')));
    expect(plan.terms, contains('第二版报价'));
  });

  test('native-pushed sourceAccessRevoked event purges excerpts, excludes index and model context, persists restart', () async {
    const secret = '原生事件撤权秘密内容999';
    final widgetState = <String, Map<String, Object?>>{};
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(mozeFrontendChannel, (call) async {
      final args = call.arguments is Map ? Map<String, Object?>.from(call.arguments as Map) : <String, Object?>{};
      if (call.method == 'getWidgetState') {
        final v = widgetState['${args['key']}'];
        return v == null ? <String, Object?>{} : jsonDecode(jsonEncode(v));
      }
      if (call.method == 'saveWidgetState') {
        widgetState['${args['key']}'] = Map<String, Object?>.from(jsonDecode(jsonEncode(args['state'])) as Map);
        return null;
      }
      if (call.method == 'getActiveWorkspace') return {'mode': 'local', 'id': null, 'workspaceEpoch': 1};
      if (call.method == 'getSurfaceSnapshot') {
        return {
          'workspaceRoot': '/ws', 'loading': false, 'error': null,
          'files': [
            {'name': '秘密合同.txt', 'path': '/ws/restricted/秘密合同.txt', 'origin': 'Moze', 'originKind': 'workspace', 'size': 10, 'modified': 1700000000000},
          ],
        };
      }
      if (call.method == 'searchMessages') {
        return [
          {'botId': 'b1', 'threadId': 't-native-ev', 'messageId': 'm-ev', 'title': '秘密合同聊天', 'snippet': secret},
        ];
      }
      if (call.method == 'mozeWorkbench') return {'tasks': const []};
      return null;
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(mozeFrontendChannel, null);
      MozePrivacyExclusions.shared.resetForTest();
    });
    MozePrivacyExclusions.shared.resetForTest();

    const ws = 'ws-native-ev';
    final folders = MozeContextFolderStore.shared;
    final added = folders.addItem(
      workspace: ws, kind: MozeContextItemKind.excerpt, title: '秘密合同摘录', content: secret,
      source: MozeSourceRef(workspace: ws, threadId: 't-native-ev', botId: 'b1'),
    );
    await folders.ensureLoaded(ws);

    final handled = await handleMozePrivacyRevocationEvent(const MethodCall('sourceAccessRevoked', {
      'threadId': 't-native-ev', 'rootPath': '/ws/restricted', 'workspace': ws, 'reason': '目录权限被用户收回',
    }));
    expect(handled, isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(MozePrivacyExclusions.shared.isRevokedThread('t-native-ev'), isTrue);
    expect(MozePrivacyExclusions.shared.isRevokedPath('/ws/restricted/a.txt'), isTrue);
    final stored = folders.foldersFor(ws).single.items.firstWhere((i) => i.id == added.item.id);
    expect(stored.content, isEmpty);
    expect(stored.isSendable, isFalse);

    final ticket = WorkspaceScope.parse({'mode': 'local', 'id': null, 'workspaceEpoch': 1})!;
    final hits = await mozeSearchProjectUnified('秘密合同', ticket, () => true);
    expect(hits.hits, isEmpty, reason: 'revoked thread and path never appear in search index');

    // Restart reload from persisted widget state.
    MozePrivacyExclusions.shared.resetForTest();
    await MozePrivacyExclusions.shared.ensureLoaded();
    expect(MozePrivacyExclusions.shared.isRevokedThread('t-native-ev'), isTrue);
    expect(MozePrivacyExclusions.shared.exclusionReasonForHit({'path': '/ws/restricted/秘密合同.txt'}), contains('目录权限被用户收回'));

    final nonEvent = await handleMozePrivacyRevocationEvent(const MethodCall('unrelatedMethod', {}));
    expect(nonEvent, isFalse);
  });
}
