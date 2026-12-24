import '../v060/context_folder.dart';
import 'action_schedule_700.dart';
import 'delegation_voice_700.dart';
import 'followup_watch_700.dart';
import 'privacy_exclusions_080.dart';

class MozeSearchQueryFilter {
  const MozeSearchQueryFilter({
    this.deviceId,
    this.kind,
    this.projectId,
    this.fromMs,
    this.toMs,
  });

  final String? deviceId; // 'local', mac id, or phone device id
  final String? kind; // message | file | task | schedule | web
  final String? projectId;
  final int? fromMs;
  final int? toMs;

  bool matches(Map<String, Object?> hit) {
    if (deviceId != null && deviceId!.isNotEmpty) {
      final originDevice = '${hit['sourceDeviceId'] ?? ''}';
      final directDevice = '${hit['deviceId'] ?? ''}';
      if (originDevice != deviceId && directDevice != deviceId) return false;
    }
    if (kind != null && kind!.isNotEmpty && '${hit['kind']}' != kind) return false;
    if (projectId != null && projectId!.isNotEmpty) {
      if ('${hit['projectId'] ?? ''}' != projectId) return false;
    }
    final timeMs = (hit['modified'] as num?)?.toInt() ??
        (hit['atMs'] as num?)?.toInt() ??
        (hit['createdAtMs'] as num?)?.toInt();
    if (fromMs != null) {
      if (timeMs == null || timeMs < fromMs!) return false;
    }
    if (toMs != null) {
      if (timeMs == null || timeMs >= toMs!) return false;
    }
    return true;
  }

  List<Map<String, Object?>> apply(Iterable<Map<String, Object?>> hits) => [
        for (final h in hits)
          if (matches(h)) h,
      ];
}

/// Previous local calendar week [Monday 00:00, next Monday 00:00).
(int, int) mozeLastWeekRange(int nowMs, int tzOffsetMinutes) {
  final local =
      DateTime.fromMillisecondsSinceEpoch(nowMs + tzOffsetMinutes * 60000, isUtc: true);
  // weekday: Mon=1 .. Sun=7
  final thisMondayDay = local.day - (local.weekday - 1);
  final thisMondayUtc = DateTime.utc(local.year, local.month, thisMondayDay);
  final lastMondayUtc = thisMondayUtc.subtract(const Duration(days: 7));
  final startMs = lastMondayUtc.millisecondsSinceEpoch - tzOffsetMinutes * 60000;
  final endMs = thisMondayUtc.millisecondsSinceEpoch - tzOffsetMinutes * 60000;
  return (startMs, endMs);
}

List<String> _cnDigits = const ['零', '一', '二', '三', '四', '五', '六', '七', '八', '九'];

/// Expands version words like 第二版 to alternative forms (第2版, v2, V2).
List<String> mozeVersionVariants(String term) {
  final m = RegExp(r'^第([一二三四五六七八九十0-9])版$').firstMatch(term);
  if (m != null) {
    final raw = m.group(1)!;
    final numVal = int.tryParse(raw) ?? _cnDigits.indexOf(raw);
    final cn = numVal >= 0 && numVal < _cnDigits.length ? _cnDigits[numVal] : raw;
    return [term, '第$cn版', '第$numVal版', 'v$numVal', 'V$numVal'];
  }
  return [term];
}

bool _containsVersionVariant(String textLower, String variant) {
  final lower = variant.toLowerCase();
  if (RegExp(r'^v[0-9]+$').hasMatch(lower)) {
    return RegExp('(?<![a-z0-9])${RegExp.escape(lower)}(?![0-9])')
        .hasMatch(textLower);
  }
  return textLower.contains(lower);
}

bool _singleTermMatches(String term, String textLower) {
  final m = RegExp(r'^(第[一二三四五六七八九十0-9]+版|v[0-9]+)(.+)$', caseSensitive: false).firstMatch(term);
  if (m != null) {
    final vPart = m.group(1)!;
    final rest = m.group(2)!;
    final variants = vPart.toLowerCase().startsWith('v')
        ? [vPart, '第${vPart.substring(1)}版']
        : mozeVersionVariants(vPart);
    return variants.any((v) => _containsVersionVariant(textLower, v)) &&
        textLower.contains(rest.toLowerCase());
  }
  if (RegExp(r'^v[0-9]+$', caseSensitive: false).hasMatch(term)) {
    return _containsVersionVariant(textLower, term);
  }
  return textLower.contains(term.toLowerCase());
}

List<String> mozeQueryTerms(String query) {
  final tokens = query
      .replaceAll(RegExp(r'(上上周|上周|上星期|本周|这周|这星期|昨天|今天|最近|收到的|收到|在|从|找|请|帮我|\s+|[，,。？?])'), '|')
      .split('|')
      .map((s) => s.trim())
      .where((s) => s.isNotEmpty && s != 'Mac' && s != 'mac' && s != 'MAC')
      .toList();
  return tokens;
}


/// Parsed natural search intent: content terms, broad candidate retrieval
/// keywords, parsed time range and device hint — computed before candidates.
class MozeParsedSearchQuery {
  const MozeParsedSearchQuery({
    required this.original,
    required this.terms,
    required this.retrievalKeywords,
    this.fromMs,
    this.toMs,
    this.deviceHint,
  });

  final String original;
  final List<String> terms;
  final List<String> retrievalKeywords;
  final int? fromMs;
  final int? toMs;
  final String? deviceHint;
}

MozeParsedSearchQuery mozeParseSearchQuery(String query,
    {int? nowMs, int? tzOffsetMinutes}) {
  final tz = tzOffsetMinutes ?? DateTime.now().timeZoneOffset.inMinutes;
  final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
  final localNow = DateTime.fromMillisecondsSinceEpoch(now + tz * 60000, isUtc: true);
  int? fromMs, toMs;
  if (RegExp(r'上上周').hasMatch(query)) {
    final lastWeek = mozeLastWeekRange(now, tz);
    final span = lastWeek.$2 - lastWeek.$1;
    fromMs = lastWeek.$1 - span;
    toMs = lastWeek.$1;
  } else if (RegExp(r'上周|上星期').hasMatch(query)) {
    final range = mozeLastWeekRange(now, tz);
    fromMs = range.$1;
    toMs = range.$2;
  } else if (RegExp(r'本周|这周|这星期').hasMatch(query)) {
    final range = mozeLastWeekRange(now, tz);
    fromMs = range.$2;
    toMs = range.$2 + (range.$2 - range.$1);
  } else if (RegExp(r'昨天').hasMatch(query)) {
    final todayUtc = DateTime.utc(localNow.year, localNow.month, localNow.day);
    toMs = todayUtc.millisecondsSinceEpoch - tz * 60000;
    fromMs = toMs - 86400000;
  } else if (RegExp(r'今天').hasMatch(query)) {
    final todayUtc = DateTime.utc(localNow.year, localNow.month, localNow.day);
    fromMs = todayUtc.millisecondsSinceEpoch - tz * 60000;
    toMs = fromMs + 86400000;
  }

  String? deviceHint;
  if (RegExp(r'\bmac\b', caseSensitive: false).hasMatch(query) ||
      RegExp(r'Mac|macOS').hasMatch(query)) {
    deviceHint = 'mac';
  }

  final terms = mozeQueryTerms(query);
  final retrieval = <String>[];
  final versionPrefix = RegExp(r'^(第[一二三四五六七八九十0-9]+版|v[0-9]+)(.+)$',
      caseSensitive: false);
  for (final t in terms) {
    final m = versionPrefix.firstMatch(t);
    final core = m != null && m.group(2)!.trim().isNotEmpty
        ? m.group(2)!.trim()
        : t.replaceAll(
            RegExp(r'(第[一二三四五六七八九十0-9]+版|v[0-9]+)', caseSensitive: false),
            '',
          ).trim();
    if (core.isNotEmpty && !retrieval.contains(core)) retrieval.add(core);
  }
  if (retrieval.isEmpty && query.trim().isNotEmpty) {
    retrieval.add(query.trim());
  }
  return MozeParsedSearchQuery(
    original: query,
    terms: terms,
    retrievalKeywords: List.unmodifiable(retrieval),
    fromMs: fromMs,
    toMs: toMs,
    deviceHint: deviceHint,
  );
}

bool mozeHitMatchesTerms(String query, String haystack) {
  final text = haystack.toLowerCase();
  final terms = mozeQueryTerms(query);
  if (terms.isEmpty) return haystack.isNotEmpty;
  for (final t in terms) {
    if (!_singleTermMatches(t, text)) return false;
  }
  return true;
}

/// Removes non-matching text from results AND drops excluded items so revoked
/// or private snippets never appear in a list or enter model context.
List<Map<String, Object?>> mozeUnifiedSearchPostFilter({
  required Iterable<Map<String, Object?>> hits,
  required String query,
  required MozeSearchQueryFilter filter,
  required MozePrivacyExclusions privacy,
}) {
  final out = <Map<String, Object?>>[];
  for (final h in hits) {
    if (privacy.isExcludedFromModelContext(h)) continue;
    if (!filter.matches(h)) continue;
    if (query.trim().isNotEmpty) {
      final hay = '${h['title'] ?? ''} ${h['name'] ?? ''} ${h['snippet'] ?? ''}';
      if (!mozeHitMatchesTerms(query, hay)) continue;
    }
    out.add(h);
  }
  return out;
}

/// Single entry point for permission revocation / private session isolation:
/// 1) Records exclusion in shared privacy registry (persisted),
/// 2) Wipes cached excerpts in context folders (content=''), unselects items.
Future<void> mozeRevokeSourceEverywhere({
  MozePrivacyExclusions? privacy,
  required MozeContextFolderStore folders,
  required String workspace,
  String? threadId,
  String? botId,
  String? rootPath,
  bool privateSession = false,
  String reason = '来源权限已撤销',
}) async {
  final effective = privacy ?? MozePrivacyExclusions.shared;
  void applyAll(MozePrivacyExclusions p) {
    if (privateSession && threadId != null && threadId.isNotEmpty) {
      p.markPrivate(threadId);
    } else {
      if (threadId != null && threadId.isNotEmpty) p.revokeThread(threadId, reason: reason);
      if (botId != null && botId.isNotEmpty) p.revokeBot(botId, reason: reason);
      if (rootPath != null && rootPath.isNotEmpty) p.revokeRoot(rootPath, reason: reason);
    }
  }
  applyAll(effective);
  if (!identical(effective, MozePrivacyExclusions.shared)) {
    applyAll(MozePrivacyExclusions.shared);
  }
  if (privateSession && threadId != null && threadId.isNotEmpty) {
    folders.purgePrivateThread(workspace: workspace, threadId: threadId);
  } else if (threadId != null || botId != null || rootPath != null) {
    folders.purgeRevokedSource(
      workspace: workspace, threadId: threadId, botId: botId, rootPath: rootPath,
    );
  }
  if (effective.persist) await effective.unawaitedSave();
  if (!identical(effective, MozePrivacyExclusions.shared)) await MozePrivacyExclusions.shared.unawaitedSave();
}

String mozePrivateSessionBoundaryText() =>
    '本地索引与项目资料缓存：标记私密后立即排除检索、模型上下文与偏好记忆建议，并清空已缓存的摘录文本。'
    '本地聊天原件：仍保留在本机会话记录中，除非你手动删除会话。'
    '远端边界：远端服务端会话日志与模型服务商推理数据不在本机清除范围内，不会自动同步到长期偏好。';

class MozeProjectContinuityPoint {
  const MozeProjectContinuityPoint({
    required this.text,
    required this.sourceKind,
    required this.sourceId,
  });
  final String text;
  final String sourceKind;
  final String sourceId;
}

class MozeProjectContinuity {
  const MozeProjectContinuity({
    required this.decisions,
    required this.openQuestions,
    required this.nextSteps,
  });
  final List<MozeProjectContinuityPoint> decisions;
  final List<MozeProjectContinuityPoint> openQuestions;
  final List<MozeProjectContinuityPoint> nextSteps;

  bool get isEmpty =>
      decisions.isEmpty && openQuestions.isEmpty && nextSteps.isEmpty;
}

/// Builds project continuity ONLY from confirmed records and active follow-ups
/// (never from private threads or unconfirmed proposals).
MozeProjectContinuity buildMozeProjectContinuity({
  required List<MozeActionDraft> drafts,
  required List<MozeScheduleEvent> events,
  required List<MozeFollowUpCase> cases,
  required bool Function(String? threadId) isExcludedThread,
}) {
  final decisions = <MozeProjectContinuityPoint>[];
  final openQuestions = <MozeProjectContinuityPoint>[];
  final nextSteps = <MozeProjectContinuityPoint>[];
  for (final d in drafts) {
    if (!d.confirmed || d.title.trim().isEmpty) continue;
    if (isExcludedThread(d.sourceEventId)) continue;
    decisions.add(MozeProjectContinuityPoint(
        text: '已确认：${d.title}', sourceKind: 'draft', sourceId: d.id));
  }
  for (final c in cases) {
    if (c.status == MozeFollowUpStatus.fulfilled ||
        c.status == MozeFollowUpStatus.cancelled ||
        c.status == MozeFollowUpStatus.suggested) {
      continue;
    }
    if (isExcludedThread(c.sourceThreadId) || isExcludedThread(c.sourceMessageId)) {
      continue;
    }
    if (c.status == MozeFollowUpStatus.newReply || c.category == MozeFollowUpCategory.waitingThem) {
      openQuestions.add(MozeProjectContinuityPoint(
          text: '待解决：${c.title}${c.deliverable.isNotEmpty ? '（交付：${c.deliverable}）' : ''}',
          sourceKind: 'followup',
          sourceId: c.id));
    }
    nextSteps.add(MozeProjectContinuityPoint(
        text: '下一步：${c.title}',
        sourceKind: 'followup',
        sourceId: c.id));
  }
  for (final e in events) {
    if (e.status != 'active') {
      continue;
    }
    nextSteps.add(MozeProjectContinuityPoint(
        text: '安排：${e.title}（${mozeFormatLocalTime(e.startAtMs, e.tzOffsetMinutes, date: true)}）',
        sourceKind: 'event',
        sourceId: e.id));
  }
  return MozeProjectContinuity(
      decisions: decisions.take(8).toList(),
      openQuestions: openQuestions.take(8).toList(),
      nextSteps: nextSteps.take(8).toList());
}

/// Generates opt-in context block for a NEW session only when explicitly requested.
String mozeBuildOptInContinuityPrompt(MozeProjectContinuity c, {required bool userOptedIn}) {
  if (!userOptedIn || c.isEmpty) return '';
  final b = StringBuffer('[项目上下文（用户选择带入；仅列已确认记录）]');
  if (c.decisions.isNotEmpty) {
    b.write('\n上次决定：');
    for (final p in c.decisions) {
      b.write('\n- ${p.text}（出处 ${p.sourceKind}:${p.sourceId}）');
    }
  }
  if (c.openQuestions.isNotEmpty) {
    b.write('\n未定问题：');
    for (final p in c.openQuestions) {
      b.write('\n- ${p.text}');
    }
  }
  if (c.nextSteps.isNotEmpty) {
    b.write('\n下一步：');
    for (final p in c.nextSteps) {
      b.write('\n- ${p.text}');
    }
  }
  return b.toString();
}

String mozeExplainPreferenceResolution(MozePrefResolution r) {
  if (r.ignoreMemory) return r.sourceLabel;
  final p = r.pref;
  final scope = switch (r.scope) {
    MozePrefScope.oneOff => '单次设置（仅当前事项，不影响长期偏好）',
    MozePrefScope.project => p?.locked == true ? '已锁定项目偏好' : '项目偏好',
    MozePrefScope.global => '全局个人偏好',
    null => r.sourceLabel,
  };
  final origin = p == null
      ? ''
      : (p.source == MozePrefSource.explicit ? '你明确设置' : '根据重复习惯推荐且经你确认');
  final refStr = p?.sourceRef;
  final labelStr = p?.label;
  final why = [
    if (refStr != null && refStr.isNotEmpty) refStr,
    if (labelStr != null && labelStr.isNotEmpty) labelStr,
  ].join(' · ');
  return '为什么这样安排：来自$scope（$origin）${why.isNotEmpty ? '：$why' : ''}。';
}
