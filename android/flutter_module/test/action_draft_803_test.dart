import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmausbot_flutter/core/sha256_digest.dart';
import 'package:openmausbot_flutter/features/v070/action_schedule_700.dart';
import 'package:openmausbot_flutter/features/v070/assistant_island_700.dart';
import 'package:openmausbot_flutter/features/v070/assistant_store_700.dart';
import 'package:openmausbot_flutter/features/v081/carry_ask_801.dart';
import 'package:openmausbot_flutter/features/v081/carry_ask_bar_801.dart';
import 'package:openmausbot_flutter/features/v083/action_draft_model_803.dart';
import 'package:openmausbot_flutter/features/v083/action_draft_session_803.dart';
import 'package:openmausbot_flutter/features/v083/action_draft_store_803.dart';
import 'package:openmausbot_flutter/features/v083/action_draft_widgets_803.dart';
import 'package:openmausbot_flutter/main.dart';
import 'package:openmausbot_flutter/widgets/chat_markdown.dart';

const _ch = MethodChannel('com.openmausbot.android/frontend');

Widget wrapZh(Widget home, {Locale locale = const Locale('zh')}) => MaterialApp(
      locale: locale,
      supportedLocales: const [Locale('en'), Locale('zh')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: home,
    );

class _DiskHostHarness {
  late Directory tempDir;
  late File stateFile;
  String? workspaceRootPath;
  Map<String, Map<String, Object?>> persisted = {};
  final List<String> nonStateChannelCalls = [];
  String? Function(String method, Map args, Map<String, Object?> body)? saveInterceptor;

  Future<void> setUp() async {
    tempDir = await Directory.systemTemp.createTemp('moze_803_state_');
    stateFile = File('${tempDir.path}/widget_state.json');
    if (await stateFile.exists()) {
      final decoded = jsonDecode(await stateFile.readAsString());
      persisted = {
        for (final e in (decoded as Map).entries)
          '${e.key}': Map<String, Object?>.from(e.value as Map),
      };
    } else {
      _flushToDiskSync();
    }
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_ch, _handle);
  }

  void _flushToDiskSync() {
    final tmp = File('${stateFile.path}.tmp');
    tmp.writeAsStringSync(jsonEncode(persisted), flush: true);
    tmp.renameSync(stateFile.path);
  }

  Map<String, Object?> readDiskKeyFresh(String key) {
    final decoded = jsonDecode(stateFile.readAsStringSync());
    final v = (decoded as Map)[key];
    return v is Map ? Map<String, Object?>.from(v) : <String, Object?>{};
  }

  Future<Object?> _handle(MethodCall call) async {
    final args = call.arguments is Map ? Map.from(call.arguments as Map) : <dynamic, dynamic>{};
    if (call.method == 'getWidgetState') {
      final decoded = jsonDecode(stateFile.readAsStringSync()) as Map;
      final v = decoded[args['key'] as String];
      if (v is Map) return Map<String, Object?>.from(v);
      return null;
    }
    if (call.method == 'saveWidgetState') {
      final key = args['key'] as String;
      final value = Map<String, Object?>.from(jsonDecode(jsonEncode(args['state'])) as Map);
      final custom = saveInterceptor?.call(call.method, args, value);
      if (custom != null) throw PlatformException(code: custom, message: 'simulated boundary save failure');
      persisted[key] = value;
      _flushToDiskSync();
      return null;
    }
    nonStateChannelCalls.add(call.method);
    if (call.method == 'getActiveWorkspace') return {'mode': 'local'};
    if (call.method == 'getSurfaceSnapshot') return {'workspaceRoot': workspaceRootPath ?? tempDir.path, 'files': <Object?>[], 'fileOps': ['actionLedger'], 'fileActionProtocol': 1};
    if (call.method == 'getChatSnapshot') {
      return {
        'threadId': 't803',
        'botId': 'bot',
        'ownerName': '助手',
        'model': '合成',
        'threads': [
          {'threadId': 't803', 'title': '803测试'}
        ],
        'messages': [
          {
            'id': 'm803-1',
            'role': 'assistant',
            'text': '结论：周五 15:30 前把报价核对结论发给李经理；随后整理归档材料。',
            'createdAtMs': 1000,
          }
        ],
        'busy': false,
      };
    }
    if (call.method == 'getChatDraft') return '';
    if (call.method == 'getChatAttachmentsDraft') return const [];
    if (call.method == 'v070TakePendingShare') return {'events': <Object?>[]};
    return null;
  }

  Future<void> tearDown() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_ch, null);
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  }
}

void main() {
  late _DiskHostHarness harness;
  int caseCounter = 0;
  String uniqueWs(String prefix) => '${prefix}_803_${++caseCounter}';

  setUp(() async {
    harness = _DiskHostHarness();
    await harness.setUp();
    harness.workspaceRootPath = (Directory('${harness.tempDir.path}/ws_root')..createSync()).path;
    final shared = ActionDraftStore.shared;
    await shared.ensureLoaded();
    for (final d in shared.allDrafts.toList()) {
      await shared.deleteDraft(d.draftId);
    }
  });

  tearDown(() async {
    await harness.tearDown();
  });

  test('Case A：预演跳过/冲突/失败严格分账，重开勾选=上次确认集合，撤销只撤完成项', () async {
    final ws = uniqueWs('ws_mix');
    final now = DateTime.now();
    final conflictStart = DateTime(now.year, now.month, now.day, 15, 0).millisecondsSinceEpoch;
    final assistant = MozeAssistant700Store.shared;
    await assistant.ensureLoaded(ws);
    await assistant.upsertEvent(
      ws,
      MozeScheduleEvent(
        id: 'ev-fixed-1',
        workspace: ws,
        title: '原有固定会议',
        startAtMs: conflictStart,
        endAtMs: conflictStart + const Duration(minutes: 60).inMilliseconds,
      ),
    );

    final store = ActionDraftStore();
    await store.ensureLoaded();

    var failBudget = 1;
    harness.saveInterceptor = (method, args, body) {
      if (failBudget > 0 && args['key'] == MozeAssistant700Store.storageKey(ws) && body.toString().contains('模拟写入失败项')) {
        failBudget--;
        return 'simulated_disk_full';
      }
      return null;
    };

    var draft = ActionDraft(
      draftId: 'draft_mix_case1',
      workspaceId: ws,
      title: '混合预演验证',
      createdAtMs: DateTime.now().millisecondsSinceEpoch,
      updatedAtMs: DateTime.now().millisecondsSinceEpoch,
      items: const [
        ActionDraftItem(id: 'it_ok', kind: ActionDraftItemKind.todo, title: '核对报价明细发给李老师'),
        ActionDraftItem(id: 'it_fail', kind: ActionDraftItemKind.todo, title: '模拟写入失败项'),
        ActionDraftItem(id: 'it_skip', kind: ActionDraftItemKind.todo, title: '用户取消的跳过项'),
        ActionDraftItem(
          id: 'it_conflict',
          kind: ActionDraftItemKind.schedule,
          title: '冲突的日程项',
          linked: true,
          dueAtMs: null,
          conflictReason: null,
        ),
      ],
    );
    // 给冲突日程项显式 15:15 时间
    draft = draft.copyWith(items: [
      for (final it in draft.items)
        if (it.id == 'it_conflict')
          it.copyWith(dueAtMs: conflictStart + const Duration(minutes: 15).inMilliseconds)
        else
          it,
    ]);
    draft = await store.evaluateConflicts(ws, draft);
    expect(draft.items.firstWhere((e) => e.id == 'it_conflict').conflictReason, isNotNull,
        reason: '预演阶段真实日程冲突检测应识别 15:15 冲突');
    await store.savePreviewDraft(draft);

    final selected = {'it_ok', 'it_fail'}; // it_skip 与 it_conflict 未勾选
    final res = await store.executeDraft(
      draft.draftId,
      selectedItemIds: selected,
      currentWorkspaceId: ws,
    );
    harness.saveInterceptor = null;

    final after = store.get(draft.draftId)!;
    expect(after.state, ActionDraftLifecycle.partial);
    expect(after.confirmedItemIds.toSet(), {'it_ok', 'it_fail'});

    final okItem = after.items.firstWhere((e) => e.id == 'it_ok');
    final failItem = after.items.firstWhere((e) => e.id == 'it_fail');
    final skipItem = after.items.firstWhere((e) => e.id == 'it_skip');
    final conflictItem = after.items.firstWhere((e) => e.id == 'it_conflict');

    expect(okItem.status, ActionDraftItemStatus.completed);
    expect(failItem.status, ActionDraftItemStatus.failed);
    expect(skipItem.status, ActionDraftItemStatus.skipped);
    expect(skipItem.skippedByUser, isTrue);
    expect(conflictItem.status, ActionDraftItemStatus.conflict);

    // 独立回读磁盘持久化 todos：只有 it_ok 被写入
    final disk = harness.readDiskKeyFresh(MozeAssistant700Store.storageKey(ws));
    final todos = (disk['todos'] as List).cast<Map>();
    expect(todos.any((t) => (t['notes'] as String).contains('moze-draft:${draft.draftId}') && t['title'] == '核对报价明细发给李老师'), isTrue);
    expect(todos.any((t) => t['title'] == '模拟写入失败项'), isFalse);
    expect(todos.any((t) => t['title'] == '用户取消的跳过项'), isFalse);
    expect(res.unverifiedCount, 0);

    // 重开预演默认勾选 = 上次确认集合（跳过项不自动复活）
    final reopened = store.applyReopenDefaults(after);
    expect(reopened.items.firstWhere((e) => e.id == 'it_ok').selected, isTrue);
    expect(reopened.items.firstWhere((e) => e.id == 'it_fail').selected, isTrue);
    expect(reopened.items.firstWhere((e) => e.id == 'it_skip').selected, isFalse);
    expect(reopened.items.firstWhere((e) => e.id == 'it_conflict').selected, isFalse);

    // 撤销：只撤已完成的 it_ok；跳过与失败/冲突项保持原样，原有日程不动
    final undoRes = await store.undoDraft(draft.draftId);
    expect(undoRes.ok, isTrue, reason: undoRes.message);
    final diskAfterUndo = harness.readDiskKeyFresh(MozeAssistant700Store.storageKey(ws));
    final todosUndo = (diskAfterUndo['todos'] as List).cast<Map>();
    expect(todosUndo.any((t) => t['title'] == '核对报价明细发给李老师'), isFalse);
    final eventsUndo = (diskAfterUndo['events'] as List).cast<Map>();
    expect(eventsUndo.any((e) => e['id'] == 'ev-fixed-1'), isTrue);
    expect(store.get(draft.draftId)!.items.firstWhere((e) => e.id == 'it_skip').status, ActionDraftItemStatus.skipped);
  });

  testWidgets('Case A2：真实预演对话框 UI 三组分账渲染与勾选/跳过分组即时迁移', (tester) async {
    final ws = uniqueWs('ws_uigrp');
    final store = ActionDraftStore();
    await store.ensureLoaded();
    final base = mozeBuildActionDraftFromSelection(
      excerpt: '提交季度总结；联系财务部确认预算',
      workspaceScope: ws,
      nowMs: DateTime.now().millisecondsSinceEpoch,
      tzOffsetMinutes: 540,
    );
    await store.savePreviewDraft(base);

    await tester.pumpWidget(wrapZh(Scaffold(
      body: Builder(
        builder: (ctx) => ElevatedButton(
          key: const ValueKey('open-preview-btn'),
          onPressed: () => showAndRunActionDraftPreview(ctx, draft: base, store: store),
          child: const Text('打开预演'),
        ),
      ),
    )));
    await tester.tap(find.byKey(const ValueKey('open-preview-btn')));
    await tester.pumpAndSettle();

    expect(find.textContaining('本次执行'), findsWidgets);
    expect(find.byKey(ValueKey('action-draft-item-${base.items[0].id}')), findsOneWidget);

    // 取消勾选第 2 项 -> 移入“本次跳过”分组
    final cb1 = find.byKey(ValueKey('action-draft-check-${base.items[1].id}'));
    await tester.ensureVisible(cb1);
    await tester.tap(cb1);
    await tester.pumpAndSettle();
    final skipGroupTitle = find.textContaining('本次跳过（1）');
    expect(skipGroupTitle, findsOneWidget);

    // 再次勾选加回 -> 跳过组消失
    final cbBack = find.byKey(ValueKey('action-draft-check-${base.items[1].id}'));
    await tester.ensureVisible(cbBack);
    await tester.tap(cbBack);
    await tester.pumpAndSettle();
    expect(find.textContaining('本次跳过（1）'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('action-draft-preview-confirm')));
    await tester.pumpAndSettle();
    final d = store.get(base.draftId)!;
    expect(d.state, ActionDraftLifecycle.succeeded);
    expect(tester.takeException(), isNull);
  });

  test('Case B1/B2：文件同名同大小同 mtime 篡改 + 预存同内容未提交，一律不报成功且不误撤', () async {
    final ws = uniqueWs('ws_filehash');
    final dir = await Directory.systemTemp.createTemp('moze_803_files_b1_');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final store = ActionDraftStore();
    await store.ensureLoaded();

    const originalText = '价格：100元整';
    const tamperedText = '价格：999元整';
    final originalBytes = utf8.encode(originalText);
    final tamperedBytes = utf8.encode(tamperedText);
    expect(originalBytes.length, tamperedBytes.length, reason: '反例前置：两串字节数必须完全相等');

    final targetPath = '${dir.path}/quote.txt';
    final draft = ActionDraft(
      draftId: 'draft_file_tamper',
      workspaceId: ws,
      title: '写入报价文件',
      createdAtMs: DateTime.now().millisecondsSinceEpoch,
      updatedAtMs: DateTime.now().millisecondsSinceEpoch,
      items: [
        ActionDraftItem(
          id: 'file1',
          kind: ActionDraftItemKind.file,
          title: '更新报价文件',
          filePath: targetPath,
          fileContent: originalText,
        ),
      ],
    );
    await store.savePreviewDraft(draft);
    final r1 = await store.executeDraft(draft.draftId, selectedItemIds: {'file1'}, allowedFileRoot: dir.path);
    expect(r1.ok, isTrue, reason: r1.message);
    final doneItem = store.get(draft.draftId)!.items.single;
    expect(doneItem.status, ActionDraftItemStatus.completed);
    final receiptSha = '${doneItem.receipt!['sha256']}';

    // 篡改：写入不同内容但字节数相同，并恢复完全相同的 mtime
    final beforeMod = File(targetPath).statSync().modified;
    File(targetPath).writeAsBytesSync(tamperedBytes, flush: true);
    File(targetPath).setLastModifiedSync(beforeMod);
    final afterStat = File(targetPath).statSync();
    final afterSha = sha256HexOfBytes(File(targetPath).readAsBytesSync());
    expect(afterStat.size, originalBytes.length, reason: '篡改后 size 不变');
    expect(afterStat.modified.millisecondsSinceEpoch, beforeMod.millisecondsSinceEpoch,
        reason: '篡改后 mtime 不变');
    expect(afterSha, isNot(receiptSha), reason: '篡改后内容 SHA-256 必须改变（反例成立）');

    // 重新核对：绝不能继续保留“已完成/成功”结论
    final rRe = await store.reconcileDraft(draft.draftId, allowedFileRoot: dir.path);
    expect(rRe.ok, isFalse);
    final recItem = store.get(draft.draftId)!.items.single;
    expect(recItem.status, isNot(ActionDraftItemStatus.completed));
    expect(store.get(draft.draftId)!.state, isNot(ActionDraftLifecycle.succeeded));

    // 目标已被外部修改时撤销也不得覆盖篡改现场
    final undoRes = await store.undoDraft(draft.draftId);
    expect(undoRes.ok, isFalse);
    expect(sha256HexOfString(File(targetPath).readAsStringSync()), afterSha);

    // B2：没有提交动作、目标却预先存在相同内容文件 -> 不显示成功，也不删除用户已有文件
    final prePath = '${dir.path}/preexisting.txt';
    File(prePath).writeAsStringSync('提前放好的报告正文', flush: true);
    final preDraft = ActionDraft(
      draftId: 'draft_file_preexist',
      workspaceId: ws,
      title: '预存文件反例',
      createdAtMs: DateTime.now().millisecondsSinceEpoch,
      updatedAtMs: DateTime.now().millisecondsSinceEpoch,
      items: const [
        ActionDraftItem(
          id: 'pf1',
          kind: ActionDraftItemKind.file,
          title: '写入预存内容',
          filePath: null,
          fileContent: '提前放好的报告正文',
        ),
      ],
    );
    final preDraftBound = preDraft.copyWith(items: [
      ActionDraftItem(
        id: 'pf1',
        kind: ActionDraftItemKind.file,
        title: '写入预存内容',
        filePath: prePath,
        fileContent: '提前放好的报告正文',
      ),
    ]);
    await store.savePreviewDraft(preDraftBound);
    final rPre = await store.executeDraft(preDraft.draftId, selectedItemIds: {'pf1'}, allowedFileRoot: dir.path);
    expect(rPre.ok, isFalse);
    expect(store.get(preDraft.draftId)!.items.single.status, isNot(ActionDraftItemStatus.completed));
    expect(File(prePath).readAsStringSync(), '提前放好的报告正文');
    await store.undoDraft(preDraft.draftId);
    expect(File(prePath).existsSync(), isTrue);
  });

  test('Case B3：文件正常丢回执 -> 磁盘回读判成功不重复写；回读也失败 -> 重启后核对成功（写计数仍为 1）', () async {
    final ws = uniqueWs('ws_lostreceipt');
    final dir = await Directory.systemTemp.createTemp('moze_803_lost_');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final path = '${dir.path}/note.txt';
    var writeCalls = 0;
    var dropReadOnce = false;

    final store1 = ActionDraftStore(
      fileWriteBoundary: (f, bytes) async {
        writeCalls++;
        // 真实落盘，但把回执丢掉
        final tmp = File('${f.path}.b_tmp');
        await tmp.writeAsBytes(bytes, flush: true);
        await tmp.rename(f.path);
        throw StateError('simulated lost receipt after commit');
      },
      fileReadBoundary: (f) async {
        if (dropReadOnce) {
          dropReadOnce = false;
          throw StateError('simulated read timeout');
        }
        return f.readAsBytes();
      },
    );
    await store1.ensureLoaded();
    final draft = ActionDraft(
      draftId: 'draft_lost_receipt_1',
      workspaceId: ws,
      title: '落盘但丢回执',
      createdAtMs: DateTime.now().millisecondsSinceEpoch,
      updatedAtMs: DateTime.now().millisecondsSinceEpoch,
      items: [
        ActionDraftItem(
          id: 'f1',
          kind: ActionDraftItemKind.file,
          title: '保存核对说明文件',
          filePath: path,
          fileContent: '这是已经落盘的真实内容',
        ),
      ],
    );
    await store1.savePreviewDraft(draft);
    dropReadOnce = true; // 写完回读第一次也超时
    final r = await store1.executeDraft(draft.draftId, selectedItemIds: {'f1'}, allowedFileRoot: dir.path);
    expect(writeCalls, 1, reason: '仅执行一次真实文件写入');
    expect(r.unverifiedCount, 1, reason: '回执与即时回读都失败时必须待核实');
    final dAfter = store1.get(draft.draftId)!;
    expect(dAfter.state, ActionDraftLifecycle.reconciling);
    expect(dAfter.items.single.status, ActionDraftItemStatus.unverified);
    expect(File(path).readAsStringSync(), '这是已经落盘的真实内容', reason: '磁盘实际已写入');

    // 模拟重启：全新 store 实例从宿主持久化加载（默认 readState 走 MethodChannel）
    final store2 = ActionDraftStore();
    await store2.ensureLoaded();
    final loaded = store2.get(draft.draftId)!;
    expect(loaded.state, ActionDraftLifecycle.reconciling);
    expect(loaded.items.single.status, ActionDraftItemStatus.unverified);

    // 重启后核对：只读核对确认已生效，绝不重写（writeCalls 仍是 1）
    final rec = await store2.reconcileDraft(draft.draftId, allowedFileRoot: dir.path);
    expect(rec.ok, isTrue, reason: rec.message);
    expect(writeCalls, 1, reason: '核对绝不触发第二次写入');
    expect(store2.get(draft.draftId)!.items.single.status, ActionDraftItemStatus.completed);

    // 重启恢复 executing 中途中断的草案：转为待核对，绝不自动补写
    final interruptPath = '${dir.path}/interrupt.txt';
    final draft2 = ActionDraft(
      draftId: 'draft_interrupted_exec',
      workspaceId: draft.workspaceId,
      title: '中断文件草案',
      createdAtMs: draft.createdAtMs,
      updatedAtMs: draft.updatedAtMs,
      state: ActionDraftLifecycle.executing,
      confirmedItemIds: const ['f2'],
      items: [
        ActionDraftItem(
          id: 'f2',
          kind: ActionDraftItemKind.file,
          title: '未执行的中断文件',
          filePath: interruptPath,
          fileContent: '不应自动补写的内容',
        ),
      ],
    );
    await store2.persistDraftUpdate(draft2);
    final store3 = ActionDraftStore();
    await store3.ensureLoaded();
    final recovered = store3.get('draft_interrupted_exec')!;
    expect(recovered.state, ActionDraftLifecycle.reconciling);
    expect(recovered.items.single.status, ActionDraftItemStatus.unverified);
    expect(File(interruptPath).existsSync(), isFalse, reason: '重启恢复绝不自动执行文件写入');
  });

  test('Case B4：重复点击确认与重跑幂等，目标只创建一次', () async {
    final ws = uniqueWs('ws_idem');
    final store = ActionDraftStore();
    await store.ensureLoaded();
    final draft = ActionDraft(
      draftId: 'draft_idem_1',
      workspaceId: ws,
      title: '幂等验证',
      createdAtMs: DateTime.now().millisecondsSinceEpoch,
      updatedAtMs: DateTime.now().millisecondsSinceEpoch,
      items: const [
        ActionDraftItem(id: 'it_a', kind: ActionDraftItemKind.todo, title: '唯一应落地的待办'),
      ],
    );
    await store.savePreviewDraft(draft);
    final results = await Future.wait([
      store.executeDraft(draft.draftId, selectedItemIds: {'it_a'}),
      store.executeDraft(draft.draftId, selectedItemIds: {'it_a'}),
      store.executeDraft(draft.draftId, selectedItemIds: {'it_a'}),
    ]);
    for (final r in results) {
      expect(r.ok, isTrue, reason: r.message);
    }
    // 再额外跑一轮（上次成功后再次触发）
    await store.executeDraft(draft.draftId, selectedItemIds: {'it_a'});
    final disk = harness.readDiskKeyFresh(MozeAssistant700Store.storageKey(ws));
    final todos = (disk['todos'] as List).cast<Map>();
    final mine = todos.where((t) => (t['notes'] as String).contains('moze-draft:draft_idem_1')).toList();
    expect(mine, hasLength(1), reason: '重复确认与重跑只产生一条真实待办');
  });

  testWidgets('Case C：暂停重启恢复步骤/锚点/未提交笔记；>72h/跨区/撤权在 Now 岛、回执、步骤页一致无一键继续', (tester) async {
    final ws = uniqueWs('ws_resume');
    final baseNow = DateTime.now().millisecondsSinceEpoch;
    final store = ActionDraftStore(nowMs: () => baseNow);
    await store.ensureLoaded();

    final draft = mozeBuildActionDraftFromSelection(
      excerpt: '先核对报价成本；再联系供应商确认交期；最后整理发送邮件草稿',
      workspaceScope: ws,
      nowMs: baseNow,
      tzOffsetMinutes: 540,
      threadId: 'thread_resume_c',
      messageId: 'msg_resume_c',
    );
    expect(draft.items.length, 3);
    await store.savePreviewDraft(draft);
    await store.pauseDraft(
      draft.draftId,
      currentStepIndex: 1,
      remainingMinutes: 12,
      stepAnchor: '第 2 段落锚点',
      stepOffset: 9,
      stepDigest: carryFingerprintOf('anchor'),
      stepFormDraft: const {'note_1': '供应商王总说周五电话确认，还未记进正式待办'},
    );

    // 全新实例重启恢复（含未提交笔记）
    final store2 = ActionDraftStore(nowMs: () => baseNow);
    await store2.ensureLoaded();
    final rDraft = store2.get(draft.draftId)!;
    expect(rDraft.currentStepIndex, 1);
    expect(rDraft.stepAnchor, '第 2 段落锚点');
    expect(rDraft.stepFormDraft['note_1'], '供应商王总说周五电话确认，还未记进正式待办');
    expect(mozeCanResumeActionDraft(rDraft, currentWorkspaceId: ws, nowMs: baseNow), isTrue);

    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(420, 1100);
    addTearDown(tester.view.reset);

    // 正常未过期：步骤页有一键继续
    await tester.pumpWidget(wrapZh(ActionDraftSessionPage(
      draftId: draft.draftId,
      store: store2,
      nowMs: () => baseNow,
    )));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('action-draft-session-note')), findsOneWidget);
    expect(find.text('供应商王总说周五电话确认，还未记进正式待办'), findsOneWidget);
    expect(find.byKey(const ValueKey('action-draft-session-resume-primary')), findsOneWidget);

    // 构造 >72h 暂停：同步放入 shared 供 Now 岛消费
    final staleDraft = rDraft.copyWith(pausedAtMs: baseNow - const Duration(hours: 73).inMilliseconds);
    await store2.persistDraftUpdate(staleDraft);
    await ActionDraftStore.shared.persistDraftUpdate(staleDraft);
    await tester.pumpWidget(wrapZh(Column(
      children: [
        MozeV070NowIsland(workspaceScope: ws, showWhenIdle: false, nowMs: baseNow),
        Expanded(
          child: SingleChildScrollView(
            child: ActionDraftReceiptStrip(
              draftId: draft.draftId,
              store: store2,
              currentWorkspaceId: ws,
              nowMs: () => baseNow,
            ),
          ),
        ),
      ],
    )));
    await tester.pumpAndSettle();

    // Now 岛：无一键继续，有查看进度与放弃
    expect(find.byKey(const ValueKey('now-island-action-draft-continue')), findsNothing);
    expect(find.byKey(const ValueKey('now-island-action-draft-view')), findsOneWidget);
    expect(find.byKey(const ValueKey('now-island-action-draft-drop')), findsOneWidget);
    expect(find.byKey(const ValueKey('now-island-resume-last')), findsNothing);
    // 回执条：无一键继续
    expect(find.byKey(ValueKey('action-draft-receipt-resume-${draft.draftId}')), findsNothing);

    // 步骤页：无一键继续
    await tester.pumpWidget(wrapZh(ActionDraftSessionPage(
      draftId: draft.draftId,
      store: store2,
      nowMs: () => baseNow,
    )));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('action-draft-session-resume-primary')), findsNothing);
    expect(find.byKey(const ValueKey('action-draft-session-blocked-notice')), findsOneWidget);

    // 跨工作区守卫：同一 draft 在其他 workspace 下也不可一键继续
    expect(mozeCanResumeActionDraft(rDraft, currentWorkspaceId: 'other_ws_only', nowMs: baseNow), isFalse);

    // 撤权：清摘录（磁盘与重启实例均不含摘录）、禁跳源、三处无一键继续
    await store2.markSourceRevoked(draft.draftId);
    await ActionDraftStore.shared.markSourceRevoked(draft.draftId);
    final rawStoreOnDisk = harness.readDiskKeyFresh(ActionDraftStore.storageKey);
    final rawDraftJson = (rawStoreOnDisk['drafts'] as Map)[draft.draftId] as Map;
    expect(rawDraftJson['excerpt'], '');
    expect(rawDraftJson['sourceRevoked'], isTrue);

    final store3 = ActionDraftStore(nowMs: () => baseNow);
    await store3.ensureLoaded();
    expect(store3.get(draft.draftId)!.excerpt, isEmpty);
    expect(mozeCanResumeActionDraft(store3.get(draft.draftId)!, currentWorkspaceId: ws, nowMs: baseNow), isFalse);

    await tester.pumpWidget(wrapZh(ActionDraftReceiptStrip(
      draftId: draft.draftId,
      store: store3,
      currentWorkspaceId: ws,
      sourceAvailable: false,
      nowMs: () => baseNow,
    )));
    await tester.pumpAndSettle();
    expect(find.byKey(ValueKey('action-draft-receipt-resume-${draft.draftId}')), findsNothing);
  });

  testWidgets('Case D1：IME 组词不清引用、不触发发送；多段引用可生成统一行动草案，取消不毁引用', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(420, 900);
    addTearDown(tester.view.reset);

    final ws = 'local';
    await ActionDraftStore.shared.ensureLoaded();
    await tester.pumpWidget(wrapZh(const FlutterChatPage(botId: 'bot', threadId: 't803')));
    await tester.pumpAndSettle();

    final mds = tester
        .widgetList<ChatMarkdown>(find.byType(ChatMarkdown))
        .where((w) => w.onCarryAsk != null)
        .toList();
    expect(mds, isNotEmpty);
    mds.first.onCarryAsk!('周五 15:30 前把报价核对结论发给李经理',
        rangeStart: 3, rangeEnd: 21, sourceText: mds.first.data);
    mds.first.onCarryAsk!('随后整理归档材料',
        rangeStart: 23, rangeEnd: 31, sourceText: mds.first.data);
    await tester.pumpAndSettle();
    expect(find.text('已选 2 段'), findsOneWidget);

    // 在真实输入框触发中文 composing 更新
    final editable = find.byType(EditableText).first;
    await tester.showKeyboard(editable);
    tester.testTextInput.updateEditingValue(const TextEditingValue(
      text: 'qing',
      selection: TextSelection.collapsed(offset: 4),
      composing: TextRange(start: 0, end: 4),
    ));
    await tester.pump();
    tester.testTextInput.updateEditingValue(const TextEditingValue(
      text: '请确认',
      selection: TextSelection.collapsed(offset: 3),
      composing: TextRange.empty,
    ));
    await tester.pumpAndSettle();

    expect(find.text('已选 2 段'), findsOneWidget, reason: 'IME 组词与提交候选期间引用不丢失');
    expect(harness.nonStateChannelCalls.where((m) => m.contains('send') || m.contains('Send')), isEmpty,
        reason: '组词过程绝不触发发送');

    // 多段引用 -> 生成行动草案；先取消，引用保留
    await tester.tap(find.byKey(const ValueKey('carry-ask-summary')));
    await tester.pumpAndSettle();
    final buildBtn = find.byKey(const ValueKey('carry-build-action-draft'));
    await tester.ensureVisible(buildBtn);
    await tester.tap(buildBtn);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('action-draft-preview-dialog')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('action-draft-preview-cancel')));
    await tester.pumpAndSettle();
    expect(find.text('已选 2 段'), findsOneWidget, reason: '取消行动预演不删除原引用草稿');

    // 再次生成并确认 -> 生成多条草案事项，引用从输入框收口移除
    await tester.tap(buildBtn);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('action-draft-preview-confirm')));
    await tester.pumpAndSettle();
    final drafts = ActionDraftStore.shared.forWorkspace(ws);
    expect(drafts.any((d) => d.items.length >= 2), isTrue, reason: '多段引用转成包含多项的同一 ActionDraft');
    expect(find.text('已选 2 段'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Case D2：320dp + 200% 大字下预演、回执条、引用列表、Now 岛均无溢出异常', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 1000);
    addTearDown(tester.view.reset);

    final ws = uniqueWs('ws_bigtext');
    final store = ActionDraftStore();
    await store.ensureLoaded();
    final baseNow = DateTime.now().millisecondsSinceEpoch;
    final draft = ActionDraft(
      draftId: 'draft_bigtext_1',
      workspaceId: ws,
      title: '一段很长很长需要在大字模式下也能完整处理而不能横向溢出的行动草案标题',
      createdAtMs: baseNow,
      updatedAtMs: baseNow,
      pausedAtMs: baseNow - const Duration(hours: 80).inMilliseconds,
      items: const [
        ActionDraftItem(id: 'b1', kind: ActionDraftItemKind.todo, title: '第一条有很长标题的待办事项确保换行', selected: true),
        ActionDraftItem(id: 'b2', kind: ActionDraftItemKind.todo, title: '第二条跳过的长标题事项', selected: false),
      ],
      state: ActionDraftLifecycle.partial,
    );
    await store.savePreviewDraft(draft);
    await ActionDraftStore.shared.persistDraftUpdate(draft);

    final carryItems = [
      for (var i = 0; i < 3; i++)
        CarryRefItem.create(
          workspace: ws,
          sourceThreadId: 't',
          sourceId: 'm$i',
          excerpt: '这是一段在 200% 字号下仍然不能溢出的引用文本片段内容 $i',
          fullContext: '全文',
          kind: CarryRefKind.text,
          sourceLabel: '助手回复',
        ),
    ];

    Widget wrapBig(Widget child) => MaterialApp(
          locale: const Locale('zh'),
          supportedLocales: const [Locale('en'), Locale('zh')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(320, 1000),
              textScaler: TextScaler.linear(2.0),
              disableAnimations: true,
            ),
            child: Scaffold(
              body: SingleChildScrollView(
                child: Padding(
                  padding: const EdgeInsets.all(8),
                  child: child,
                ),
              ),
            ),
          ),
        );

    // 1. 引用 chips 折叠与展开
    await tester.pumpWidget(wrapBig(CarryAskContextRow(
      items: carryItems,
      onRemove: (_) {},
      onMove: (_, __) {},
      onJumpToSource: (_) {},
    )));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: 'CarryAsk 折叠态 200% 无溢出');

    await tester.tap(find.byKey(const ValueKey('carry-ask-summary')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: 'CarryAsk 展开态 200% 无溢出');

    // 2. 回执条（partial 多按钮）
    await tester.pumpWidget(wrapBig(ActionDraftReceiptStrip(
      draftId: draft.draftId,
      store: store,
      currentWorkspaceId: ws,
      nowMs: () => baseNow,
    )));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: '回执条 200% 无溢出');

    // 3. Now 岛（过期暂停）
    await tester.pumpWidget(wrapBig(MozeV070NowIsland(
      workspaceScope: ws,
      showWhenIdle: false,
      nowMs: baseNow,
    )));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: 'Now 岛续做行 200% 无溢出');

    // 4. 预演对话框（窄屏单栏分支）
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('zh'),
      supportedLocales: const [Locale('en'), Locale('zh')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: MediaQuery(
        data: const MediaQueryData(size: Size(320, 1000), textScaler: TextScaler.linear(2.0)),
        child: ActionDraftPreviewDialog(draftId: draft.draftId, store: store),
      ),
    ));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: '预演对话框 320dp + 200% 无溢出');
  });

  testWidgets('Case D3：Esc 只关闭预演一层、不误退底层页面，且取消未确认草案', (tester) async {
    final ws = uniqueWs('ws_esc');
    final store = ActionDraftStore();
    await store.ensureLoaded();
    final draft = mozeBuildActionDraftFromSelection(
      excerpt: '安排周五把材料寄出',
      workspaceScope: ws,
      nowMs: DateTime.now().millisecondsSinceEpoch,
      tzOffsetMinutes: 540,
    );

    var outerEscCount = 0;
    await tester.pumpWidget(wrapZh(Scaffold(
      body: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.escape): () => outerEscCount++,
        },
        child: Focus(
          autofocus: true,
          child: Builder(
            builder: (ctx) => TextButton(
              key: const ValueKey('open-esc-dialog'),
              onPressed: () => showAndRunActionDraftPreview(ctx, draft: draft, store: store),
              child: const Text('底层页面按钮'),
            ),
          ),
        ),
      ),
    )));
    await tester.tap(find.byKey(const ValueKey('open-esc-dialog')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('action-draft-preview-dialog')), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('action-draft-preview-dialog')), findsNothing);
    expect(find.text('底层页面按钮'), findsOneWidget, reason: '底层页面未被连带 pop');
    expect(outerEscCount, 0, reason: 'Esc 事件被预演消费，未冒泡给底层处理器');
    expect(store.get(draft.draftId), isNull, reason: 'Esc 取消预演清理未确认临时草案');
  });
  testWidgets('Case E：预览一键加“导出 Markdown 文件”真实入口 -> 确认写盘回读 -> 回执撤销删除文件', (tester) async {
    final ws = uniqueWs('ws_md_export');
    final root = harness.workspaceRootPath!;
    final store = ActionDraftStore();
    await store.ensureLoaded();
    final draft = mozeBuildActionDraftFromSelection(
      excerpt: '把结论整理成一份本地 Markdown 摘要保存',
      workspaceScope: ws,
      nowMs: DateTime.now().millisecondsSinceEpoch,
      tzOffsetMinutes: 540,
    );
    await store.savePreviewDraft(draft);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(420, 1000);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(wrapZh(Scaffold(
      body: Builder(
        builder: (ctx) => ElevatedButton(
          key: const ValueKey('case-e-open'),
          onPressed: () => showAndRunActionDraftPreview(ctx, draft: draft, store: store),
          child: const Text('打开'),
        ),
      ),
    )));
    await tester.tap(find.byKey(const ValueKey('case-e-open')));
    await tester.pumpAndSettle();

    final addBtn = find.byKey(const ValueKey('action-draft-add-md-export'));
    await tester.ensureVisible(addBtn);
    await tester.tap(addBtn);
    await tester.pumpAndSettle();
    final withFile = store.get(draft.draftId)!;
    final fileItems = withFile.items.where((e) => e.kind == ActionDraftItemKind.file).toList();
    expect(fileItems, hasLength(1), reason: '从预览按钮真实添加了文件导出子项');
    final targetPath = fileItems.single.filePath!;
    expect(targetPath.startsWith('$root/'), isTrue);
    expect(File(targetPath).existsSync(), isFalse, reason: '确认前文件绝不落盘');

    // 确认执行并等待真实写盘与回读完成
    final confirmE = find.byKey(const ValueKey('action-draft-preview-confirm'));
    await tester.ensureVisible(confirmE);
    await tester.tap(confirmE);
    await tester.pumpAndSettle();

    expect(File(targetPath).existsSync(), isTrue, reason: '确认后文件真实写入工作区磁盘');
    final bytes = File(targetPath).readAsBytesSync();
    final doneItem = store.get(draft.draftId)!.items.firstWhere((e) => e.kind == ActionDraftItemKind.file);
    expect(doneItem.status, ActionDraftItemStatus.completed);
    expect(doneItem.receipt!['sha256'], sha256HexOfBytes(bytes), reason: '回执记录磁盘实际字节哈希');

    // 从消息回执条点击撤销 -> 文件被真实移除
    await tester.pumpWidget(wrapZh(Scaffold(
      body: ActionDraftReceiptStrip(draftId: draft.draftId, store: store, currentWorkspaceId: ws),
    )));
    await tester.pumpAndSettle();
    final undoBtn = find.byKey(ValueKey('action-draft-receipt-undo-${draft.draftId}'));
    expect(undoBtn, findsOneWidget);
    await tester.tap(undoBtn);
    await tester.pumpAndSettle();
    expect(File(targetPath).existsSync(), isFalse, reason: '撤销已从磁盘删除刚导出的文件');
    expect(tester.takeException(), isNull);
  });
}
