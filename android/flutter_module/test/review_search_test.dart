import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmausbot_flutter/features/v060/context_folder.dart';
import 'package:openmausbot_flutter/features/v060/source_ref.dart';
import 'package:openmausbot_flutter/features/v070/action_schedule_700.dart';
import 'package:openmausbot_flutter/features/v070/assistant_store_700.dart';
import 'package:openmausbot_flutter/features/v070/delegation_voice_700.dart';
import 'package:openmausbot_flutter/features/v070/privacy_exclusions_080.dart';
import 'package:openmausbot_flutter/features/v070/project_context_080.dart';
import 'package:openmausbot_flutter/productivity_501.dart';
import 'package:openmausbot_flutter/workspace_scope.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.openmausbot.android/frontend');
  late Map<String, Map<String, Object?>> widgetState;
  late List<Map<String, Object?>> mockSearchFiles;

  setUp(() {
    widgetState = {};
    mockSearchFiles = [];
    MozePrivacyExclusions.shared.resetForTest();
    MozeAssistant700Store.shared.resetForTest();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'getWidgetState') {
        return widgetState['${(call.arguments as Map)['key']}'] ?? <String, Object?>{};
      }
      if (call.method == 'saveWidgetState') {
        final args = call.arguments as Map;
        widgetState['${args['key']}'] = Map<String, Object?>.from(args['state'] as Map);
        return null;
      }
      if (call.method == 'getActiveWorkspace') {
        return {'mode': 'local', 'id': null, 'workspaceEpoch': 1, 'workspaceSwitching': false};
      }
      if (call.method == 'searchMessages') {
        return [
          {
            'botId': 'bot1', 'threadId': 't-revoked', 'messageId': 'm1',
            'title': '第二版报价聊天', 'snippet': '绝密不可泄露的聊天文摘',
          },
          {
            'botId': 'bot1', 'threadId': 't-normal', 'messageId': 'm2',
            'title': '普通周报记录', 'snippet': '正常可见摘要',
          },
        ];
      }
      if (call.method == 'getSurfaceSnapshot') {
        return {
          'loading': false,
          'error': null,
          'workspaceRoot': '/ws',
          'workspaceId': 'default',
          'fileOps': ['copy', 'move', 'trash', 'restore'],
          'files': mockSearchFiles,
          'trashedFiles': const [],
        };
      }
      if (call.method == 'mozeWorkbench') {
        return {'tasks': const [], 'cursor': null};
      }
      return null;
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    MozePrivacyExclusions.shared.resetForTest();
    MozeAssistant700Store.shared.resetForTest();
  });

  test('revoked permission removes excerpts from search AND model context, shows reason, survives restart', () async {
    const ws = 'ws-p06-revoke';
    final folders = MozeContextFolderStore.shared;
    final secretText = '绝密报价明细第一百二十元整';
    folders.addItem(
      workspace: ws,
      kind: MozeContextItemKind.excerpt,
      title: 't-revoked 的报价摘录',
      content: secretText,
      source: MozeSourceRef(workspace: ws, threadId: 't-revoked', botId: 'bot1', contentDigest: mozeSha256Hex(secretText)),
    );
    folders.addItem(
      workspace: ws,
      kind: MozeContextItemKind.excerpt,
      title: '保留的公开材料',
      content: '公开周报内容',
      source: MozeSourceRef(workspace: ws, threadId: 't-normal', botId: 'bot1'),
    );
    await folders.ensureLoaded(ws);

    final privacy = MozePrivacyExclusions(storageKey: 'p06-excl-1');
    await mozeRevokeSourceEverywhere(
      privacy: privacy, folders: folders, workspace: ws,
      threadId: 't-revoked', rootPath: '/ws/private-dir', reason: '目录授权已撤销',
    );

    // Context folder model payload contains zero revoked excerpt or snippet.
    final f = folders.foldersFor(ws).single;
    final revokedItems = f.items.where((i) => i.source.threadId == 't-revoked').toList();
    expect(revokedItems, isNotEmpty);
    for (final item in revokedItems) {
      expect(item.content, isEmpty);
      expect(item.isSendable, isFalse);
    }
    final preview = folders.buildSendPreview(
        workspace: ws, folderId: f.id, recipientAssistant: 'bot1', recipientModelOrUnknown: null);
    final outbound = folders.buildOutboundContextText(preview);
    expect(outbound.contains(secretText), isFalse);
    expect(outbound.contains('公开周报内容'), isTrue);

    // Live search via real mozeSearchProjectUnified bridge returns no revoked row/snippets.
    mockSearchFiles = [
      {
        'name': '合同.txt', 'path': '/ws/private-dir/合同.txt', 'origin': 'Moze',
        'originKind': 'workspace', 'size': 10, 'modified': DateTime.now().millisecondsSinceEpoch,
      },
      {
        'name': '普通笔记.txt', 'path': '/ws/docs/普通笔记.txt', 'origin': 'Moze',
        'originKind': 'workspace', 'size': 10, 'modified': DateTime.now().millisecondsSinceEpoch,
      },
    ];
    // Query matching file names so mozeSearchWorkspace returns candidates before privacy filter.
    final ticket = WorkspaceScope.parse({'mode': 'local', 'id': null, 'workspaceEpoch': 1})!;
    final fileHits = await mozeSearchWorkspace('合同', ticket, () => true);
    expect(fileHits.hits.where((h) => h['kind'] == 'file'), isEmpty,
        reason: 'revoked directory must be excluded in real search entry');
    final msgHits = await mozeSearchProjectUnified('普通', ticket, () => true);
    expect(msgHits.hits.every((h) => h['threadId'] != 't-revoked'), isTrue);

    // Reason lookup works for forbidden items.
    expect(privacy.exclusionReasonForHit({'path': '/ws/private-dir/合同.txt'}), contains('目录授权已撤销'));

    // Restart: new privacy instance loads persisted exclusions -> still excluded.
    final restartedPrivacy = MozePrivacyExclusions(storageKey: 'p06-excl-1');
    await restartedPrivacy.ensureLoaded();
    expect(restartedPrivacy.isRevokedThread('t-revoked'), isTrue);
    expect(restartedPrivacy.isRevokedPath('/ws/private-dir/sub/a.txt'), isTrue);
  });

  test('private session excluded from search, model context, continuity and preference suggestions; boundary explained', () async {
    const ws = 'ws-p06-private';
    final privacy = MozePrivacyExclusions(persist: false);
    final folders = MozeContextFolderStore.shared;
    final privateText = '私密会话里的报价底牌数字';
    folders.addItem(
      workspace: ws,
      kind: MozeContextItemKind.excerpt,
      title: '私密讨论记录',
      content: privateText,
      source: MozeSourceRef(workspace: ws, threadId: 't-private-1', botId: 'bot1'),
    );
    await mozeRevokeSourceEverywhere(
      privacy: privacy, folders: folders, workspace: ws,
      threadId: 't-private-1', privateSession: true,
    );
    expect(privacy.isExcludedFromModelContext({'threadId': 't-private-1', 'snippet': privateText}), isTrue);
    final f = folders.foldersFor(ws).single;
    expect(f.items.single.content, isEmpty);
    expect(f.items.single.isSendable, isFalse);

    // Continuity summary excludes private thread and unconfirmed drafts.
    final drafts = [
      MozeActionDraft(id: 'd1', workspace: ws, rawText: '', receivedAtMs: 100, tzOffsetMinutes: 540,
          title: '私密已确认决定', confirmed: true, sourceEventId: 't-private-1'),
      MozeActionDraft(id: 'd2', workspace: ws, rawText: '', receivedAtMs: 100, tzOffsetMinutes: 540,
          title: '公开已确认决定', confirmed: true),
      MozeActionDraft(id: 'd3', workspace: ws, rawText: '', receivedAtMs: 100, tzOffsetMinutes: 540,
          title: '未确认提案不应进入', confirmed: false),
    ];
    final cont = buildMozeProjectContinuity(drafts: drafts, events: const [], cases: const [],
        isExcludedThread: privacy.isPrivateThread);
    expect(mozeBuildOptInContinuityPrompt(cont, userOptedIn: false), isEmpty);
    final prompt = mozeBuildOptInContinuityPrompt(cont, userOptedIn: true);
    expect(prompt.contains('公开已确认决定'), isTrue);
    expect(prompt.contains('私密已确认决定'), isFalse);
    expect(prompt.contains('未确认提案不应进入'), isFalse);

    // Store preference suggestions from private thread are dropped.
    final store = MozeAssistant700Store.shared;
    await store.ensureLoaded('local', force: true);
    // Set shared registry's private thread id for guard check.
    MozePrivacyExclusions.shared.markPrivate('t-private-1');
    await store.saveSuggestedPreferences('local', [
      const MozePreference(id: 'sug-private', kind: MozePrefKind.replyStyle, scope: MozePrefScope.global,
          source: MozePrefSource.suggested, value: '简短', createdAtMs: 1000, sourceRef: 'from thread t-private-1'),
      const MozePreference(id: 'sug-public', kind: MozePrefKind.replyStyle, scope: MozePrefScope.global,
          source: MozePrefSource.suggested, value: '正式', createdAtMs: 1001, sourceRef: 'from thread t-normal'),
    ]);
    final ids = store.prefsFor('local').map((p) => p.id).toList();
    expect(ids.contains('sug-private'), isFalse);
    expect(ids.contains('sug-public'), isTrue);
    expect(mozePrivateSessionBoundaryText(), contains('远端边界'));
  });

  test('preference one-off does not pollute global, correction is atomic and explained, ignoreMemory works', () async {
    final store = MozeAssistant700Store.shared;
    await store.ensureLoaded('local', force: true);
    const ws = 'local';
    await store.upsertPreference(ws, const MozePreference(
      id: 'g-early', kind: MozePrefKind.earlyArrival, scope: MozePrefScope.global,
      source: MozePrefSource.explicit, value: 10, createdAtMs: 1000, label: '提前十分钟',
    ));
    await store.upsertPreference(ws, const MozePreference(
      id: 'o-early', kind: MozePrefKind.earlyArrival, scope: MozePrefScope.oneOff,
      source: MozePrefSource.explicit, value: 25, createdAtMs: 2000, eventId: 'ev-special',
    ));

    final r1 = mozeResolvePreference(prefs: store.prefsFor(ws), kind: MozePrefKind.earlyArrival, workspace: ws, nowMs: 5000, eventId: 'ev-special');
    expect(r1.value, 25);
    expect(r1.scope, MozePrefScope.oneOff);
    final r2 = mozeResolvePreference(prefs: store.prefsFor(ws), kind: MozePrefKind.earlyArrival, workspace: ws, nowMs: 5000, eventId: 'ev-other');
    expect(r2.value, 10, reason: 'one-off never leaks to other events or global');
    final globals = store.prefsFor(ws).where((p) => p.scope == MozePrefScope.global && p.kind == MozePrefKind.earlyArrival).toList();
    expect(globals.single.value, 10);

    // Correct global preference -> atomic disable old + insert new with provenance.
    final corrected = await store.correctPreference(ws, 'g-early', 15, note: '用户要求改为提前15分钟', nowMs: 6000);
    expect(corrected.value, 15);
    expect(store.prefsFor(ws).firstWhere((p) => p.id == 'g-early').status, 'disabled');
    final r3 = mozeResolvePreference(prefs: store.prefsFor(ws), kind: MozePrefKind.earlyArrival, workspace: ws, nowMs: 7000, eventId: 'ev-other');
    expect(r3.value, 15);
    expect(mozeExplainPreferenceResolution(r3), contains('为什么这样安排'));
    expect(mozeExplainPreferenceResolution(r3), contains('全局个人偏好'));
    expect(mozeExplainPreferenceResolution(r3), contains('更正自 g-early'));

    // Invalid correction rejected before mutating store.
    final countBefore = store.prefsFor(ws).length;
    expect(() => store.correctPreference(ws, 'g-early', 9999), throwsA(isA<MozeStoreFailure>()));
    expect(store.prefsFor(ws).length, countBefore);

    // ignoreMemory returns null for this run only.
    final ignore = mozeResolvePreference(prefs: store.prefsFor(ws), kind: MozePrefKind.earlyArrival, workspace: ws, nowMs: 7000, ignoreMemory: true);
    expect(ignore.value, isNull);
    expect(ignore.ignoreMemory, isTrue);
  });

  test('last-week second-version quote natural terms and device/time/kind filters', () async {
    // Wednesday 2026-12-23 12:00 UTC+8.
    final nowMs = DateTime.utc(2026, 12, 23, 4, 0).millisecondsSinceEpoch;
    final range = mozeLastWeekRange(nowMs, 480);
    expect(DateTime.fromMillisecondsSinceEpoch(range.$1 + 480 * 60000, isUtc: true).weekday, DateTime.monday);
    expect(range.$2 - range.$1, 7 * 86400000);
    expect(DateTime.fromMillisecondsSinceEpoch(range.$2 + 480 * 60000, isUtc: true), DateTime.utc(2026, 12, 21));

    expect(mozeHitMatchesTerms('上周 Mac 收到的第二版报价', '报价 V2 final.pdf'), isTrue);
    expect(mozeHitMatchesTerms('上周 Mac 收到的第二版报价', '第2版 报价单'), isTrue);
    expect(mozeHitMatchesTerms('上周 Mac 收到的第二版报价', '第一版报价.pdf'), isFalse);
    expect(mozeHitMatchesTerms('上周 Mac 收到的第二版报价', '第二版说明书'), isFalse);

    final inLastWeek = range.$1 + 3600000;
    final thisWeek = range.$2 + 3600000;
    final ticket = WorkspaceScope.parse({'mode': 'local', 'id': null, 'workspaceEpoch': 1})!;
    mockSearchFiles = [
      {'name': '报价 v2.pdf', 'path': '/ws/报价 v2.pdf', 'origin': 'Moze Mac', 'originKind': 'workspace', 'size': 100, 'modified': inLastWeek},
      {'name': '报价 v2 新版.pdf', 'path': '/ws/报价 v2 新版.pdf', 'origin': 'Moze Mac', 'originKind': 'workspace', 'size': 100, 'modified': thisWeek},
      {'name': '第一版报价.pdf', 'path': '/ws/第一版报价.pdf', 'origin': 'Moze Mac', 'originKind': 'workspace', 'size': 100, 'modified': inLastWeek},
    ];
    // Note base mozeSearchWorkspace keyword matches literal query on name; use version base term so candidates return,
    // then filter by time range + version terms.
    final res = await mozeSearchProjectUnified('上周 Mac 收到的第二版报价',
        ticket, () => true,
        filter: MozeSearchQueryFilter(kind: 'file', deviceId: 'local', fromMs: range.$1, toMs: range.$2));
    final names = res.hits.map((h) => h['title']).toList();
    print('full sentence results = $names'); expect(names, contains('报价 v2.pdf'));
    expect(names, isNot(contains('报价 v2 新版.pdf')));

    final filteredTerms = mozeUnifiedSearchPostFilter(
      hits: [
        {'title': '报价 v2.pdf', 'snippet': 'a'},
        {'title': '第一版报价.pdf', 'snippet': 'b'},
        {'title': '报价 v2 说明书.pdf', 'snippet': 'c'},
      ],
      query: '第二版报价',
      filter: const MozeSearchQueryFilter(),
      privacy: MozePrivacyExclusions(persist: false),
    );
    // '报价 v2.pdf' has 报价 and v2 -> match; '报价 v2 说明书.pdf' also matches version+报价 terms (documented keyword-level filter).
    expect(filteredTerms.length, 2);
    expect(filteredTerms.first['title'], '报价 v2.pdf');
  });
}
