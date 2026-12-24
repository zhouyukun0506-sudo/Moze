class MozeProactivePolicy {
  const MozeProactivePolicy({
    this.quietStartHour = -1,
    this.quietEndHour = -1,
    this.dailyCap = 5,
    this.exemptProjectIds = const {},
    this.mutedProjectIds = const {},
  });

  final int quietStartHour;
  final int quietEndHour;
  final int dailyCap;

  /// Projects explicitly exempt from quiet hours and daily cap.
  final Set<String> exemptProjectIds;

  /// Projects muted entirely for proactive delivery.
  final Set<String> mutedProjectIds;
}

class MozeProactiveCandidate {
  const MozeProactiveCandidate({
    required this.eventKey,
    required this.title,
    required this.atMs,
    required this.sourceDevice,
    this.projectId,
    this.priority = 1, // 0 low, 1 normal, 2 high
    this.reason = '',
  });

  final String eventKey;
  final String title;
  final int atMs;
  final String sourceDevice;
  final String? projectId;
  final int priority;
  final String reason;
}

class MozeProactiveDecision {
  const MozeProactiveDecision({
    required this.shown,
    required this.deferred,
    required this.suppressedReasons,
  });

  final List<MozeProactiveCandidate> shown;
  final Map<String, int> deferred; // eventKey -> resumeAtMs
  final Map<String, String> suppressedReasons; // eventKey -> reason
}

bool mozeInQuietHours(int atMs, int startHour, int endHour, int tzOffsetMinutes) {
  if (startHour < 0 || endHour < 0 || startHour == endHour) return false;
  final local = DateTime.fromMillisecondsSinceEpoch(atMs + tzOffsetMinutes * 60000, isUtc: true);
  final h = local.hour;
  if (startHour < endHour) return h >= startHour && h < endHour;
  return h >= startHour || h < endHour;
}

int mozeNextQuietEndMs(int atMs, int startHour, int endHour, int tzOffsetMinutes) {
  final local = DateTime.fromMillisecondsSinceEpoch(atMs + tzOffsetMinutes * 60000, isUtc: true);
  final todayEnd = DateTime.utc(local.year, local.month, local.day, endHour).millisecondsSinceEpoch - tzOffsetMinutes * 60000;
  if (endHour > startHour || todayEnd > atMs) {
    if (todayEnd > atMs) return todayEnd;
  }
  final nextEnd = DateTime.utc(local.year, local.month, local.day + 1, endHour).millisecondsSinceEpoch - tzOffsetMinutes * 60000;
  return nextEnd;
}

/// Bounded proactive delivery (#38):
/// - Same eventKey from two devices merges into one notification (both sources
///   recorded via merged candidate list / count).
/// - "这次忽略" via ignoredEventKeys suppresses only this occurrence.
/// - Quiet hours defer non-exempt items to quiet end.
/// - Daily cap counts only non-exempt shown items; priority + time order.
/// Returns merged sources map separately so UI can explain 触发依据与去重。
MozeProactiveDecision selectMozeProactiveAlerts({
  required List<MozeProactiveCandidate> candidates,
  required MozeProactivePolicy policy,
  required int nowMs,
  required int tzOffsetMinutes,
  Set<String> ignoredOnceKeys = const {},
  Set<String> mutedTodayIds = const {},
  int alreadyShownTodayCount = 0,
}) {
  final mergedByKey = <String, MozeProactiveCandidate>{};
  final sourcesByKey = <String, Set<String>>{};
  for (final c in candidates) {
    sourcesByKey.putIfAbsent(c.eventKey, () => {}).add(c.sourceDevice);
    final prev = mergedByKey[c.eventKey];
    if (prev == null || (c.priority != prev.priority ? c.priority > prev.priority : c.atMs < prev.atMs)) {
      mergedByKey[c.eventKey] = c;
    }
  }

  final suppressed = <String, String>{};
  final deferred = <String, int>{};
  final eligible = <MozeProactiveCandidate>[];
  for (final entry in mergedByKey.entries) {
    final key = entry.key;
    final c = entry.value;
    final pId = c.projectId ?? '';
    if (ignoredOnceKeys.contains(key) || mutedTodayIds.contains(key)) {
      suppressed[key] = '本次已忽略（仅忽略这一次，后续新事件仍提醒）';
      continue;
    }
    if (policy.mutedProjectIds.contains(pId) && pId.isNotEmpty) {
      suppressed[key] = '属于已静默的项目例外';
      continue;
    }
    final exempt = pId.isNotEmpty && policy.exemptProjectIds.contains(pId);
    if (!exempt && mozeInQuietHours(nowMs, policy.quietStartHour, policy.quietEndHour, tzOffsetMinutes)) {
      deferred[key] = mozeNextQuietEndMs(nowMs, policy.quietStartHour, policy.quietEndHour, tzOffsetMinutes);
      continue;
    }
    eligible.add(c);
  }

  eligible.sort((a, b) {
    final pa = policy.exemptProjectIds.contains(a.projectId ?? '') ? 3 : a.priority;
    final pb = policy.exemptProjectIds.contains(b.projectId ?? '') ? 3 : b.priority;
    if (pa != pb) return pb.compareTo(pa);
    return a.atMs.compareTo(b.atMs);
  });

  final shown = <MozeProactiveCandidate>[];
  var count = alreadyShownTodayCount;
  for (final c in eligible) {
    final exempt = (c.projectId ?? '').isNotEmpty && policy.exemptProjectIds.contains(c.projectId);
    if (!exempt && count >= policy.dailyCap) {
      suppressed[c.eventKey] = '已达每日主动提醒上限（${policy.dailyCap} 条），不打扰';
      continue;
    }
    shown.add(c);
    if (!exempt) count++;
  }
  return MozeProactiveDecision(
      shown: shown, deferred: deferred, suppressedReasons: suppressed);
}

Set<String> mozeProactiveMergedSourceDevices(
        List<MozeProactiveCandidate> candidates, String eventKey) =>
    {for (final c in candidates) if (c.eventKey == eventKey) c.sourceDevice};
