import 'action_schedule_700.dart';
import 'delegation_voice_700.dart';
import 'followup_watch_700.dart';

enum MozePendingBucket { decide, waitingOther, inProgress, recovery }

String mozePendingBucketLabel(MozePendingBucket b) => switch (b) {
      MozePendingBucket.decide => '等我决定',
      MozePendingBucket.waitingOther => '等别人',
      MozePendingBucket.inProgress => '进行中',
      MozePendingBucket.recovery => '需要恢复',
    };

class MozeUnifiedPendingItem {
  MozeUnifiedPendingItem({
    required this.key,
    required this.bucket,
    required this.title,
    required this.dueOrSortMs,
    required this.detail,
    List<String>? sourceKinds,
    List<String>? sourceRefs,
  })  : sourceKinds = List<String>.from(sourceKinds ?? const []),
        sourceRefs = List<String>.from(sourceRefs ?? const []);

  final String key;
  final MozePendingBucket bucket;
  final String title;
  final int dueOrSortMs;
  final String detail;
  final List<String> sourceKinds;
  final List<String> sourceRefs;

  bool get hasMultipleSources => sourceKinds.length > 1;
}

String _norm(String s) => s.replaceAll(RegExp(r'\s+'), '').toLowerCase();

/// Builds one deduplicated pending list across drafts, follow-ups, task plans
/// and event follow-up reminders. Items linked by the same draft stem, shared
/// reminderId or identical title merge into one entry with combined sources.
List<MozeUnifiedPendingItem> computeMozeUnifiedPending({
  required List<MozeActionDraft> drafts,
  required List<MozeFollowUpCase> cases,
  required List<MozeDelegationPlan> plans,
  required List<MozeScheduleEvent> events,
  required int nowMs,
  List<String> unavailableSources = const [],
}) {
  final byKey = <String, MozeUnifiedPendingItem>{};
  final entryKeyByRef = <String, String>{};

  String bucketKey(String stem) => 'item:$stem';
  void mergeInto(MozeUnifiedPendingItem target, String kind, String ref,
      {MozePendingBucket? bucket}) {
    if (!target.sourceKinds.contains(kind)) target.sourceKinds.add(kind);
    if (!target.sourceRefs.contains(ref)) target.sourceRefs.add(ref);
    entryKeyByRef[ref] = target.key;
  }

  // 1. Follow-up cases.
  final caseOrder = <MozeUnifiedPendingItem>[];
  for (final c in cases) {
    if (c.status == MozeFollowUpStatus.fulfilled ||
        c.status == MozeFollowUpStatus.cancelled ||
        c.status == MozeFollowUpStatus.suggested) {
      continue;
    }
    if (c.status == MozeFollowUpStatus.snoozed &&
        (c.snoozeUntilMs == null || c.snoozeUntilMs! > nowMs)) {
      continue;
    }
    final stem = c.id.startsWith('case_') ? c.id.substring(5) : null;
    final key = stem != null ? bucketKey(stem) : 'case:${c.id}';
    MozePendingBucket b;
    String detail;
    switch (c.status) {
      case MozeFollowUpStatus.newReply:
        b = MozePendingBucket.decide;
        detail = '收到新回复，承诺尚未兑现';
        break;
      case MozeFollowUpStatus.unknown:
        b = MozePendingBucket.recovery;
        detail = '还无法核实：来源离线或授权不可用';
        break;
      case MozeFollowUpStatus.snoozed:
        b = MozePendingBucket.waitingOther;
        detail = '延后事项已到恢复时间';
        break;
      case MozeFollowUpStatus.active:
        if (c.category == MozeFollowUpCategory.waitingThem) {
          b = MozePendingBucket.waitingOther;
          detail = c.counterpartName == null ? '等对方回复或交付' : '等 ${c.counterpartName} 回复';
        } else if (c.category == MozeFollowUpCategory.waitingDeviceOrRun) {
          b = MozePendingBucket.inProgress;
          detail = '等设备或任务交付回执';
        } else {
          b = MozePendingBucket.decide;
          detail = '需要我兑现或推进';
        }
        break;
      default:
        b = MozePendingBucket.inProgress;
        detail = '跟进中';
    }
    final item = MozeUnifiedPendingItem(
      key: key,
      bucket: b,
      title: c.title,
      dueOrSortMs: c.dueAtMs,
      detail: detail,
      sourceKinds: ['followup'],
      sourceRefs: [c.id],
    );
    byKey[key] = item;
    caseOrder.add(item);
    entryKeyByRef[c.id] = key;
    if (c.reminderId != null && c.reminderId!.isNotEmpty) {
      entryKeyByRef['rem:${c.reminderId}'] = key;
    }
    if (stem != null) {
      entryKeyByRef[bucketKey(stem)] = key;
    }
  }

  // 2. Unconfirmed drafts (awaiting user's decision).
  for (final d in drafts) {
    if (d.confirmed || !d.selected) continue;
    final stemKey = bucketKey(d.id);
    final existingKey = entryKeyByRef[stemKey];
    if (existingKey != null && byKey.containsKey(existingKey)) {
      mergeInto(byKey[existingKey]!, 'draft', d.id, bucket: MozePendingBucket.decide);
      continue;
    }
    final key = 'draft:${d.id}';
    byKey[key] = MozeUnifiedPendingItem(
      key: key,
      bucket: MozePendingBucket.decide,
      title: d.title,
      dueOrSortMs: d.startAtMs ?? d.receivedAtMs,
      detail: '待确认草案',
      sourceKinds: ['draft'],
      sourceRefs: [d.id],
    );
  }

  // 3. Event reminders linked to cases/drafts (never double-count).
  for (final e in events) {
    if (e.status == 'done' || e.status == 'cancelled') continue;
    final followReminders = e.reminders.where((r) => r.kind == 'followup' && r.active).toList();
    if (followReminders.isEmpty) continue;
    final stem = e.id.startsWith('ev_') ? e.id.substring(3) : null;
    final linkedKey = entryKeyByRef['rem:${e.id}'] ??
        (stem != null ? entryKeyByRef[bucketKey(stem)] : null);
    if (linkedKey != null && byKey.containsKey(linkedKey)) {
      for (final r in followReminders) {
        mergeInto(byKey[linkedKey]!, 'reminder', r.id);
      }
      continue;
    }
    final key = 'event:${e.id}';
    byKey[key] = MozeUnifiedPendingItem(
      key: key,
      bucket: MozePendingBucket.waitingOther,
      title: e.title,
      dueOrSortMs: followReminders.first.atMs,
      detail: '有独立跟进提醒',
      sourceKinds: ['reminder'],
      sourceRefs: [for (final r in followReminders) r.id],
    );
  }

  // 4. Delegation/task plans.
  for (final p in plans) {
    if (p.status == 'done' || p.status == 'cancelled') continue;
    final nt = _norm(p.title);
    String? matchedKey;
    for (final e in byKey.values) {
      if (_norm(e.title) == nt) {
        matchedKey = e.key;
        break;
      }
    }
    MozePendingBucket b;
    String detail;
    if (p.status == 'needsVerify' || p.status == 'paused' || p.status == 'failed') {
      b = MozePendingBucket.recovery;
      detail = switch (p.status) {
        'needsVerify' => '结果待核对，需要恢复或确认',
        'paused' => '已暂停，可恢复',
        _ => '任务失败，需要恢复处理',
      };
    } else if (p.status == 'awaitingUser') {
      b = MozePendingBucket.decide;
      detail = '等待用户选择或授权';
    } else {
      b = MozePendingBucket.inProgress;
      detail = '正在执行或排队';
    }
    if (matchedKey != null && byKey.containsKey(matchedKey)) {
      final target = byKey[matchedKey]!;
      if (!target.sourceKinds.contains('plan')) target.sourceKinds.add('plan');
      target.sourceRefs.add(p.id);
      continue;
    }
    final key = 'plan:${p.id}';
    byKey[key] = MozeUnifiedPendingItem(
      key: key,
      bucket: b,
      title: p.title,
      dueOrSortMs: p.createdAtMs,
      detail: detail,
      sourceKinds: ['plan'],
      sourceRefs: [p.id],
    );
  }

  final list = byKey.values.toList()
    ..sort((a, b) => a.dueOrSortMs.compareTo(b.dueOrSortMs));
  return list;
}

List<MozeUnifiedPendingItem> filterMozePendingByBucket(
        List<MozeUnifiedPendingItem> all, MozePendingBucket bucket) =>
    [for (final e in all) if (e.bucket == bucket) e];

// ---------------------------------------------------------------- Snooze 03
enum MozeSnoozeMode { afternoon, nextOpen, deviceOnline }

class MozeSnoozeDecision {
  const MozeSnoozeDecision({
    required this.allowed,
    required this.reason,
    this.snoozeUntilMs,
    this.snoozeTag = '',
  });

  final bool allowed;
  final String reason;
  final int? snoozeUntilMs;
  final String snoozeTag;
}

MozeSnoozeDecision mozeBuildSnoozeDecision({
  required MozeSnoozeMode mode,
  required int nowMs,
  required int tzOffsetMinutes,
  bool locked = false,
  String? deviceId,
}) {
  if (locked) {
    return const MozeSnoozeDecision(
        allowed: false, reason: '锁定事项不会被悄悄改期或延后');
  }
  switch (mode) {
    case MozeSnoozeMode.afternoon:
      final local = DateTime.fromMillisecondsSinceEpoch(nowMs + tzOffsetMinutes * 60000, isUtc: true);
      int targetLocal(int dayOffset, int hour) =>
          DateTime.utc(local.year, local.month, local.day + dayOffset, hour).millisecondsSinceEpoch -
          tzOffsetMinutes * 60000;
      final until = local.hour < 14
          ? targetLocal(0, 14)
          : (local.hour < 18 ? targetLocal(0, 18) : targetLocal(1, 14));
      return MozeSnoozeDecision(
          allowed: true, reason: '延后到下午', snoozeUntilMs: until, snoozeTag: 'until_time');
    case MozeSnoozeMode.nextOpen:
      return const MozeSnoozeDecision(
          allowed: true, reason: '下次打开 Moze 时恢复', snoozeTag: 'next_open');
    case MozeSnoozeMode.deviceOnline:
      if (deviceId == null || deviceId.trim().isEmpty) {
        return const MozeSnoozeDecision(
            allowed: false, reason: '请先指定上线后要提醒的设备');
      }
      return MozeSnoozeDecision(
          allowed: true,
          reason: '设备上线后恢复',
          snoozeTag: 'device_online:$deviceId');
  }
}

bool mozeIsSnoozeDueNow({
  required String snoozeTag,
  int? snoozeUntilMs,
  required int nowMs,
  bool appOpened = false,
  Set<String> onlineDeviceIds = const {},
}) {
  if (snoozeTag == 'next_open') return appOpened;
  if (snoozeTag.startsWith('device_online:')) {
    final id = snoozeTag.substring('device_online:'.length);
    return onlineDeviceIds.contains(id);
  }
  return snoozeUntilMs != null && nowMs >= snoozeUntilMs;
}

// ---------------------------------------------------- Status query (#05)
class MozeStatusQueryAnswer {
  const MozeStatusQueryAnswer({
    required this.ambiguous,
    required this.message,
    this.statusLabel,
    this.source,
    this.blocker,
    this.candidates = const [],
    this.targetId,
  });

  final bool ambiguous;
  final String message;
  final String? statusLabel;
  final String? source;
  final String? blocker;
  final List<String> candidates;
  final String? targetId;
}

MozeStatusQueryAnswer answerMozeStatusQuery({
  required String query,
  required List<MozeFollowUpCase> cases,
  required List<MozeDelegationPlan> plans,
  required int nowMs,
}) {
  final q = query.trim();
  final candidates = <({String id, String title, String statusLabel, String source, String? blocker, String kind})>[];

  for (final c in cases) {
    if (c.status == MozeFollowUpStatus.cancelled) continue;
    final label = switch (c.status) {
      MozeFollowUpStatus.newReply => '收到回复（尚未兑现）',
      MozeFollowUpStatus.fulfilled => '已兑现',
      MozeFollowUpStatus.unknown => '无法核实',
      MozeFollowUpStatus.snoozed => '已延后静音',
      _ => '跟进中',
    };
    final source = [
      if (c.counterpartAccountId != null) '账号 ${c.counterpartAccountId}',
      if (c.counterpartName != null) c.counterpartName,
      if (c.sourceThreadId != null) '线程 ${c.sourceThreadId}',
    ].join(' · ');
    final blocker = c.status == MozeFollowUpStatus.unknown
        ? '授权来源离线、不可用或已撤权，不能当作对方没回复'
        : (c.status == MozeFollowUpStatus.newReply ? '仅有回复，缺少兑现交付证据' : null);
    candidates.add((id: c.id, title: c.title, statusLabel: label,
        source: source.isEmpty ? '本地跟进记录' : source, blocker: blocker, kind: 'case'));
  }
  for (final p in plans) {
    if (p.status == 'done' || p.status == 'cancelled') continue;
    final label = switch (p.status) {
      'needsVerify' => '无法核实（结果待回读）',
      'failed' => '失败（未确认完成）',
      'paused' => '已暂停',
      'awaitingUser' => '待用户确认',
      _ => '进行中',
    };
    candidates.add((
      id: p.id,
      title: p.title,
      statusLabel: label,
      source: '任务计划 ${p.initiatorDevice} → ${p.recipientDeviceId ?? '本机'}',
      blocker: p.status == 'needsVerify' ? '对端回执未核实，需先核对再决定是否重发' : null,
      kind: 'plan',
    ));
  }

  final keywords = q.replaceAll(RegExp(r'(刚才|那件事|怎么样|如何|进展|的|了|\s+)'), '');
  var matches = candidates.where((c) {
    if (keywords.isEmpty) return true;
    return keywords.split(RegExp(r'[，,。？?]')).any((k) => k.isNotEmpty && c.title.contains(k));
  }).toList();
  if (matches.isEmpty && q.contains('刚才')) {
    matches = List.of(candidates)
      ..sort((a, b) {
        final ca = cases.where((c) => c.id == a.id).firstOrNull;
        final cb = cases.where((c) => c.id == b.id).firstOrNull;
        return (cb?.createdAtMs ?? 0).compareTo(ca?.createdAtMs ?? 0);
      });
    if (matches.length > 1) matches = matches.take(1).toList();
  }
  if (matches.isEmpty) {
    return const MozeStatusQueryAnswer(
        ambiguous: false, message: '没有找到可核对的进行中或已完成事项记录。');
  }
  if (matches.length > 1) {
    return MozeStatusQueryAnswer(
      ambiguous: true,
      message: '找到 ${matches.length} 个候选事项，请确认你问的是哪一件。',
      candidates: [for (final m in matches) m.title],
    );
  }
  final m = matches.first;
  return MozeStatusQueryAnswer(
    ambiguous: false,
    message: '${m.title}：${m.statusLabel}${m.blocker != null ? '（${m.blocker}）' : ''}',
    statusLabel: m.statusLabel,
    source: m.source,
    blocker: m.blocker,
    targetId: m.id,
  );
}
