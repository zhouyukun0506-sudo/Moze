import 'package:flutter_test/flutter_test.dart';
import 'package:openmausbot_flutter/features/v081/delta_models_801.dart';

void main() {
  group('② 阅读岔路', () {
    test('reuses existing branch identity instead of forking twice', () {
      const branches = [
        BranchOriginCandidate(threadId: 'br-1', originThreadId: 't1', originMessageId: 'm10'),
        BranchOriginCandidate(threadId: 'br-2', originThreadId: 't1', originMessageId: 'm20'),
      ];
      expect(findExistingBranchThreadId(branches, 'm20', excludeThreadId: 't1'), 'br-2');
      expect(findExistingBranchThreadId(branches, 'm30', excludeThreadId: 't1'), isNull);
      expect(findExistingBranchThreadId(branches, 'm10', excludeThreadId: 'br-1'), isNull);
    });

    test('classifies missing parent and unsettled exits cleanly', () {
      expect(
          classifyBranchOrigin(
              originPresentInSource: true,
              nativeErrorCode: 'message_not_found_in_branch'),
          BranchOriginAvailability.missingInOrigin);
      expect(
          classifyBranchOrigin(originPresentInSource: false),
          BranchOriginAvailability.missingInOrigin);
      expect(
          classifyBranchOrigin(
              originPresentInSource: true, nativeErrorCode: 'message_not_settled'),
          BranchOriginAvailability.unsettled);
      expect(
          classifyBranchOrigin(originPresentInSource: true),
          BranchOriginAvailability.ready);
    });
  });

  group('③ 方案对照', () {
    test('itinerary fields, conflicts, unknown for missing, tz and currency notes', () {
      const a = '''
出发时间：周五 14:00
到达时间：周五 18:30（UTC+8）
费用：CNY ¥1200
交通：高铁 G12
''';
      const b = '''
出发：周五 14:00
费用：JPY 24000 円
交通：高铁 G12
''';
      final r = analyzePlanCompare(a, b, zh: true);
      expect(r.kind, PlanCompareKind.itinerary);
      expect(r.mode, PlanCompareMode.fields);
      final byKey = {for (final f in r.fields) f.key: f};
      expect(byKey['出发']!.changed, isFalse);
      expect(byKey['交通']!.changed, isFalse);
      expect(byKey['费用']!.changed, isTrue);
      expect(byKey.containsKey('到达'), isTrue);
      expect(byKey['到达']!.missingRight, isTrue);
      expect(byKey['到达']!.rightValue, '未知');
      expect(byKey['到达']!.leftValue.contains('18:30'), isTrue);
      expect(r.equalFields.map((f) => f.key), containsAll(['出发', '交通']));
      expect(r.unitTimezoneNotes.any((n) => n.contains('时区')), isTrue);
      expect(r.unitTimezoneNotes.any((n) => n.contains('未做汇率换算')), isTrue);
    });

    test('study assumption slot and missing marker', () {
      final r = analyzePlanCompare(
        '方法：每天间隔复习\n假设：每天能保证30分钟\n检验：周末自测',
        '方法：集中刷题\n假设：周末集中3小时',
        zh: true,
      );
      expect(r.kind, PlanCompareKind.study);
      final byKey = {for (final f in r.fields) f.key: f};
      expect(byKey['方法']!.changed, isTrue);
      expect(byKey['检验']!.rightValue, '未知');
      expect(byKey['检验']!.missingRight, isTrue);
    });

    test('writing passages vs unstructured text never guesses field diffs', () {
      final w = analyzePlanCompare(
        '第一段：晨光落在桌上，我们讨论初稿的方向。\n\n第二段：下午把结论收敛为两条行动。',
        '第一段：晨光落在桌上，我们重新讨论了初稿的方向。\n\n第二段：下午把结论收敛为三条行动。',
        zh: true,
      );
      expect(w.kind, PlanCompareKind.writing);
      expect(w.mode, PlanCompareMode.writing);
      expect(w.leftParagraphs.length, 2);

      final u = analyzePlanCompare('好，就这么办吧。', '我觉得再想想也可以。', zh: true);
      expect(u.mode, PlanCompareMode.unstructured);
      expect(u.fields, isEmpty, reason: '无结构文本禁止猜测字段差异');
    });
  });

  group('④ 离开后有何变化', () {
    test('dedupes by id and cursor, not timestamp; foreground switch is not read', () async {
      final persisted = <String, Map<String, Object?>>{};
      final ledger = AwayChangesLedger(
        readState: (k) async => persisted[k],
        writeState: (k, v) async => persisted[k] = v,
      );
      await ledger.restore();
      final t0 = DateTime(2026, 12, 23, 15).millisecondsSinceEpoch;
      final initial = [
        {'id': 'old1', 'text': '旧回复', 'createdAt': t0},
      ];
      ledger.observeAliveBotMessages('t1', initial);
      expect(ledger.summaryFor('t1', initial,
          isFailed: (_) => false, needsDecision: (_) => false, labelOf: (m) => '${m['text']}').isEmpty, isTrue);

      // 离开期间到达 3 条新 bot 消息：两条时间戳完全相同 + 一条需决定
      final after = [
        ...initial,
        {'id': 'n1', 'text': '完成A', 'createdAt': t0 + 1000},
        {'id': 'n2', 'text': '完成B（与A同时间戳）', 'createdAt': t0 + 1000},
        {'id': 'n3', 'text': '请确认方案', 'createdAt': t0 + 2000, 'requestPending': true},
      ];
      ledger.observeAliveBotMessages('t1', after);
      var s = ledger.summaryFor('t1', after,
          isFailed: (_) => false,
          needsDecision: (m) => m['requestPending'] == true,
          labelOf: (m) => '${m['text']}');
      expect(s.entries.length, 3, reason: '同时间戳两条不同消息都不能被吞');
      expect(s.completedCount, 2);
      expect(s.decisionCount, 1);

      // 模拟切回前台：只查询 summary，未点「读到这里」，条目仍在
      s = ledger.summaryFor('t1', after,
          isFailed: (_) => false,
          needsDecision: (m) => m['requestPending'] == true,
          labelOf: (m) => '${m['text']}');
      expect(s.entries.length, 3, reason: '切前台不等于读完');

      // 用户点「读到这里」（到 n2 游标处）→ 只有游标之后的仍保留
      final n2Cursor = s.entries.firstWhere((e) => e.messageId == 'n2').cursor;
      await ledger.markReadUpTo('t1', n2Cursor);
      s = ledger.summaryFor('t1', after,
          isFailed: (_) => false,
          needsDecision: (m) => m['requestPending'] == true,
          labelOf: (m) => '${m['text']}');
      expect(s.entries.map((e) => e.messageId).toList(), ['n3']);

      // 删除与撤权同步清掉引用：n3 从存活列表消失后不再出现
      ledger.observeAliveBotMessages('t1', after.where((m) => m['id'] != 'n3').toList());
      s = ledger.summaryFor('t1', after.where((m) => m['id'] != 'n3').toList(),
          isFailed: (_) => false,
          needsDecision: (m) => m['requestPending'] == true,
          labelOf: (m) => '${m['text']}');
      expect(s.isEmpty, isTrue, reason: '零变化或已删除引用均不出现');
    });

    test('restart restores persisted cursor so missed items still surface', () async {
      final persisted = <String, Map<String, Object?>>{};
      Future<Map<String, Object?>?> rd(String k) async => persisted[k];
      Future<void> wr(String k, Map<String, Object?> v) async => persisted[k] = v;
      final first = AwayChangesLedger(readState: rd, writeState: wr);
      await first.restore();
      final base = [
        {'id': 'a', 'text': '旧'},
      ];
      first.observeAliveBotMessages('t1', base);
      final lastId = base.last['id']!;
      final cursorMap = <String, int>{'a': 1};
      // 推进已读游标到 a
      await first.markReadUpTo('t1', 1);
      expect(cursorMap[lastId], 1);

      final second = AwayChangesLedger(readState: rd, writeState: wr);
      await second.restore();
      final withNew = [
        ...base,
        {'id': 'b', 'text': '离开后的失败', 'turnSucceeded': false},
      ];
      // 由于本地时钟重启归零，这里用显式单调事件游标 cursorOf（真实接线传 SSE seq）
      final persistedSeed = AwayChangesLedger(readState: rd, writeState: wr);
      await persistedSeed.restore();
      persistedSeed.observeAliveBotMessages('t1', base, cursorOf: (m) => m['id'] == 'a' ? 10 : null);
      await persistedSeed.markReadUpTo('t1', 10);
      final fresh = AwayChangesLedger(readState: rd, writeState: wr);
      await fresh.restore();
      fresh.observeAliveBotMessages('t1', withNew, cursorOf: (m) => m['id'] == 'a' ? 10 : 11);
      final s = fresh.summaryFor('t1', withNew,
          cursorOf: (m) => m['id'] == 'a' ? 10 : 11,
          isFailed: (m) => m['turnSucceeded'] == false,
          needsDecision: (_) => false,
          labelOf: (m) => '${m['text']}');
      expect(s.entries.length, 1);
      expect(s.entries.single.kind, AwayChangeKind.failed);
    });
  });

  group('⑤ 我有 15 分钟', () {
    final now = DateTime(2026, 12, 23, 14, 0).millisecondsSinceEpoch;
    test('5/15/30 budgets respect busy windows and never auto-move schedule', () {
      final candidates = [
        const TimeFitCandidate(id: 't1', title: '回一封简短邮件', sourceKind: 'todo', rawKind: 'todo', estimateMinutes: 10, detail: '邮箱已登录'),
        const TimeFitCandidate(id: 't2', title: '整理季度复盘提纲', sourceKind: 'todo', rawKind: 'todo', estimateMinutes: 25),
        const TimeFitCandidate(id: 't3', title: '审阅方案', sourceKind: 'todo', rawKind: 'todo'),
      ];
      final busy = [
        TimeFitBusyWindow(startMs: now + 12 * 60000, endMs: now + 60 * 60000, title: '部门周会'),
      ];
      final r15 = computeTimeFit(
          budgetMinutes: 15,
          nowMs: now,
          candidates: candidates,
          busyWindows: busy,
          zh: true);
      expect(r15.fits.map((o) => o.candidate.id).toList(), ['t1']);
      expect(r15.fits.first.materialsText.contains('邮箱'), isTrue);
      expect(r15.unknownDuration.map((c) => c.id).toList(), ['t3']);
      expect(r15.deferred.length, 1);

      // 本人补充未知耗时 8 分钟后立即可匹配
      final r15b = computeTimeFit(
          budgetMinutes: 15,
          nowMs: now,
          candidates: candidates,
          busyWindows: busy,
          manualEstimates: {'t3': 8},
          zh: true);
      expect(r15b.fits.map((o) => o.candidate.id), contains('t3'));

      // 5 分钟片时 10 分钟任务也放不下，且给清楚解释，不挪日程
      final r5 = computeTimeFit(
          budgetMinutes: 5,
          nowMs: now,
          candidates: [candidates[0]],
          busyWindows: busy,
          zh: true);
      expect(r5.fits, isEmpty);
      expect(r5.emptyReason, isNotNull);
      expect(r5.emptyReason!.contains('不为你自动挪动任何日程') || r5.emptyReason!.contains('不会为你自动挪动'), isTrue);

      // 30 分钟片（但 12 分钟后有固定日程占用）同样不会撞车
      final r30 = computeTimeFit(
          budgetMinutes: 30,
          nowMs: now,
          candidates: candidates,
          busyWindows: busy,
          zh: true);
      expect(r30.fits.map((o) => o.candidate.id), ['t1']);
    });

    test('offline/permission excluded and pause is separate from completion', () {
      final r = computeTimeFit(
        budgetMinutes: 15,
        nowMs: now,
        candidates: const [
          TimeFitCandidate(id: 'net', title: '拉取云端表格', sourceKind: 'today', rawKind: 'source', estimateMinutes: 5, needsOnline: true),
          TimeFitCandidate(id: 'perm', title: '修改受限目录', sourceKind: 'today', rawKind: 'todo', estimateMinutes: 5, available: false),
        ],
        busyWindows: const [],
        deviceOnline: false,
        zh: true,
      );
      expect(r.fits, isEmpty);
      expect(r.unavailable.length, 2);

      final progress = TimeFitProgressLedger();
      progress.pauseItem(itemId: 'net', title: '拉取云端表格', note: '已完成字段映射一半', nowMs: now);
      expect(progress.pausedRecords.length, 1);
      expect(progress.pausedFor('net')!.note, contains('一半'));
      progress.clearPaused('net');
      expect(progress.pausedRecords, isEmpty);
    });
  });

  group('⑥ 变更预演', () {
    test('cancel item recomputes conflicts; stale/expired draft invalidates confirm', () {
      final session = ChangePreviewSession(
        createdAtMs: 1000,
        ttlMs: 5000,
        inputVersion: ChangePreviewSession.fingerprintVersion(
          operation: 'reschedule',
          targetScope: 'ws-a',
          permissionContext: 'calendar-write',
          itemFingerprints: const ['e1@10'],
        ),
        items: const [
          PreviewChangeItem(id: 'dep', objectLabel: '出发时间', reason: '随会议顺延', beforeText: '13:00', afterText: '14:00', alternativeText: '保持 13:00 不变（取消本项）', selected: true, reversible: true, category: 'departure'),
          PreviewChangeItem(id: 'rem', objectLabel: '会前提醒', reason: '联动顺延', beforeText: '12:30', afterText: '13:30', alternativeText: '保持原提醒（取消本项）', selected: true, reversible: true, category: 'reminder'),
        ],
      );
      session.recomputeConflicts((sel) => sel.length == 2 ? const ['出发与提醒同时调整会重叠'] : const []);
      expect(session.canConfirm(nowMs: 2000, currentInputVersion: session.inputVersion), isFalse);

      // 取消其中一项，冲突重算消失
      session.toggleSelected('dep', false);
      session.recomputeConflicts((sel) => sel.any((e) => e.id == 'dep') && sel.length > 1 ? const ['冲突'] : const []);
      expect(session.conflicts, isEmpty);
      expect(session.canConfirm(nowMs: 2000, currentInputVersion: session.inputVersion), isTrue);

      // 权限/范围/版本变化：inputVersion 不同 → 旧确认失效
      expect(session.isStale(currentInputVersion: 'other-scope-perm', nowMs: 2000), isTrue);
      expect(session.canConfirm(nowMs: 2000, currentInputVersion: 'other-scope-perm'), isFalse);
      // 超时过期 → 旧确认失效
      expect(session.canConfirm(nowMs: 7000, currentInputVersion: session.inputVersion), isFalse);
    });

    test('external/irreversible requires separate confirm and never promises recall', () {
      final session = ChangePreviewSession(
        createdAtMs: 0,
        inputVersion: 'v1',
        items: const [
          PreviewChangeItem(id: 'send', objectLabel: '给客户发邮件', reason: '确认行程后通知', beforeText: '未发送', afterText: '发送变更邮件给 3 人', alternativeText: '暂不发送，仅保存草稿', selected: true, reversible: false, external: true, irreversible: true, category: 'external'),
        ],
      );
      expect(session.canConfirm(nowMs: 1, currentInputVersion: 'v1'), isFalse);
      session.confirmSpecial('send', true);
      expect(session.canConfirm(nowMs: 1, currentInputVersion: 'v1'), isTrue);
      expect(session.items.first.undoScopeZh(), contains('无法承诺撤回'));
    });

    test('partial failure never reported as full success; retry only verified failures', () {
      final partial = describeBatchOutcome(
          attempted: 3, completed: 2, failed: 1, unverified: 0, cancelled: 0, undone: 0, zh: true);
      expect(partial.contains('未全部完成'), isTrue);
      expect(partial.contains('整批 3 项已完成'), isFalse);

      final unver = describeBatchOutcome(
          attempted: 2, completed: 1, failed: 0, unverified: 1, cancelled: 0, undone: 0, zh: true);
      expect(unver.contains('待核实 1'), isTrue);

      final allOk = describeBatchOutcome(
          attempted: 2, completed: 2, failed: 0, unverified: 0, cancelled: 0, undone: 0, zh: true);
      expect(allOk.contains('整批 2 项已完成'), isTrue);

      final ids = retryableFailureIds(const [
        (id: 'f1', isVerifiedFailure: true),
        (id: 'u1', isVerifiedFailure: false), // unverified 丢回执不重试
        (id: 'c1', isVerifiedFailure: true),
      ]);
      expect(ids, ['f1', 'c1']);
    });
  });
}
