// Moze 0.7.0 (700) F1/F2 — external content to actionable items, personal
// schedule, travel/prep blocks, conflict detection, reschedule plans and ICS.

class MozeActionMaterial {
  const MozeActionMaterial({
    required this.id,
    required this.kind,
    required this.title,
    required this.text,
    this.page,
    this.sourceEventId,
    this.path,
    this.mime,
    this.bytes,
    this.sha256,
  });
  final String id;
  final String kind; // text | pdf | image_ocr | image_no_text | binary | file
  final String title;
  final String text;
  final int? page;
  final String? sourceEventId;
  final String? path;
  final String? mime;
  final int? bytes;
  final String? sha256;
}

class MozeFieldEvidence {
  const MozeFieldEvidence({
    required this.quote,
    this.start = -1,
    this.end = -1,
    this.materialId,
    this.page,
    this.left,
    this.top,
    this.right,
    this.bottom,
  });
  final String quote;
  final int start;
  final int end;
  final String? materialId;
  final int? page;

  /// Optional bounding box in source-image pixels for on-device OCR evidence.
  final double? left;
  final double? top;
  final double? right;
  final double? bottom;

  bool get hasRegion =>
      left != null && top != null && right != null && bottom != null;

  MozeFieldEvidence copyWith({
    String? quote,
    int? start,
    int? end,
    String? materialId,
    int? page,
    double? left,
    double? top,
    double? right,
    double? bottom,
  }) =>
      MozeFieldEvidence(
        quote: quote ?? this.quote,
        start: start ?? this.start,
        end: end ?? this.end,
        materialId: materialId ?? this.materialId,
        page: page ?? this.page,
        left: left ?? this.left,
        top: top ?? this.top,
        right: right ?? this.right,
        bottom: bottom ?? this.bottom,
      );

  Map<String, Object?> toJson() => {
        'quote': quote,
        'start': start,
        'end': end,
        if (materialId != null) 'materialId': materialId,
        if (page != null) 'page': page,
        if (left != null) 'left': left,
        if (top != null) 'top': top,
        if (right != null) 'right': right,
        if (bottom != null) 'bottom': bottom,
      };
  static MozeFieldEvidence? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final q = raw['quote'];
    if (q is! String) return null;
    return MozeFieldEvidence(
      quote: q,
      start: raw['start'] is num ? (raw['start'] as num).toInt() : -1,
      end: raw['end'] is num ? (raw['end'] as num).toInt() : -1,
      materialId:
          raw['materialId'] is String ? raw['materialId'] as String : null,
      page: raw['page'] is num ? (raw['page'] as num).toInt() : null,
      left: raw['left'] is num ? (raw['left'] as num).toDouble() : null,
      top: raw['top'] is num ? (raw['top'] as num).toDouble() : null,
      right: raw['right'] is num ? (raw['right'] as num).toDouble() : null,
      bottom: raw['bottom'] is num ? (raw['bottom'] as num).toDouble() : null,
    );
  }
}

enum MozeActionKind { todo, schedule, followup, delegate }

/// A locally owned todo. It has no invented calendar interval: a due time is
/// optional and only exists when the person supplied one.
class MozeLocalTodo {
  const MozeLocalTodo({
    required this.id,
    required this.workspace,
    required this.title,
    required this.createdAtMs,
    this.notes = '',
    this.dueAtMs,
    this.sourceEventId,
    this.projectId,
    this.status = 'active',
    this.completedAtMs,
  });

  final String id;
  final String workspace;
  final String title;
  final int createdAtMs;
  final String notes;
  final int? dueAtMs;
  final String? sourceEventId;
  final String? projectId;
  final String status; // active | done | cancelled
  final int? completedAtMs;

  bool get active => status == 'active';

  MozeLocalTodo copyWith({
    String? title,
    String? notes,
    int? dueAtMs,
    bool clearDue = false,
    String? status,
    int? completedAtMs,
    bool clearCompleted = false,
    String? projectId,
  }) =>
      MozeLocalTodo(
        id: id,
        workspace: workspace,
        title: title ?? this.title,
        createdAtMs: createdAtMs,
        notes: notes ?? this.notes,
        dueAtMs: clearDue ? null : (dueAtMs ?? this.dueAtMs),
        sourceEventId: sourceEventId,
        projectId: projectId ?? this.projectId,
        status: status ?? this.status,
        completedAtMs:
            clearCompleted ? null : (completedAtMs ?? this.completedAtMs),
      );

  Map<String, Object?> toJson() => {
        'id': id,
        'workspace': workspace,
        'title': title,
        'createdAtMs': createdAtMs,
        'notes': notes,
        if (dueAtMs != null) 'dueAtMs': dueAtMs,
        if (sourceEventId != null) 'sourceEventId': sourceEventId,
        if (projectId != null) 'projectId': projectId,
        'status': status,
        if (completedAtMs != null) 'completedAtMs': completedAtMs,
      };

  static MozeLocalTodo? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final workspace = raw['workspace'];
    final title = raw['title'];
    if (id is! String ||
        id.isEmpty ||
        workspace is! String ||
        workspace.isEmpty ||
        title is! String ||
        title.trim().isEmpty) {
      return null;
    }
    int? mi(String key) => raw[key] is num ? (raw[key] as num).toInt() : null;
    return MozeLocalTodo(
      id: id,
      workspace: workspace,
      title: title.trim(),
      createdAtMs: mi('createdAtMs') ?? 0,
      notes: raw['notes'] is String ? raw['notes'] as String : '',
      dueAtMs: mi('dueAtMs'),
      sourceEventId: raw['sourceEventId'] is String
          ? raw['sourceEventId'] as String
          : null,
      projectId: raw['projectId'] is String ? raw['projectId'] as String : null,
      status: raw['status'] is String ? raw['status'] as String : 'active',
      completedAtMs: mi('completedAtMs'),
    );
  }
}

class MozeActionDraft {
  MozeActionDraft({
    required this.id,
    required this.workspace,
    required this.rawText,
    required this.receivedAtMs,
    required this.tzOffsetMinutes,
    required this.title,
    this.startAtMs,
    this.endAtMs,
    this.location,
    this.counterpart,
    this.deadlineAtMs,
    this.bringItems = const [],
    this.travelMinutes,
    this.prepMinutes,
    this.earlyArrivalMinutes,
    this.followUpCondition,
    this.followUpAtMs,
    this.followUpLeadingMinutes,
    this.forbidAutoSend = false,
    this.needsConfirm = false,
    this.selected = true,
    this.kind = MozeActionKind.schedule,
    this.confirmed = false,
    this.evidence = const {},
    this.materials = const [],
    this.sourceEventId,
    this.projectId,
  });

  final String id;
  final String workspace;
  final String rawText;
  final int receivedAtMs;
  final int tzOffsetMinutes;
  final String title;
  final int? startAtMs;
  final int? endAtMs;
  final String? location;
  final String? counterpart;
  final int? deadlineAtMs;
  final List<String> bringItems;
  final int? travelMinutes;
  final int? prepMinutes;
  final int? earlyArrivalMinutes;
  final String? followUpCondition;
  final int? followUpAtMs;
  final int? followUpLeadingMinutes;
  final bool forbidAutoSend;
  final bool needsConfirm;
  final bool selected;
  final MozeActionKind kind;
  final bool confirmed;
  final Map<String, MozeFieldEvidence> evidence;
  final List<MozeActionMaterial> materials;
  final String? sourceEventId;
  final String? projectId;

  MozeActionDraft copyWith({
    String? title,
    int? startAtMs,
    int? endAtMs,
    String? location,
    String? counterpart,
    int? deadlineAtMs,
    List<String>? bringItems,
    int? travelMinutes,
    int? prepMinutes,
    int? earlyArrivalMinutes,
    String? followUpCondition,
    int? followUpAtMs,
    int? followUpLeadingMinutes,
    bool? forbidAutoSend,
    bool? needsConfirm,
    bool? selected,
    MozeActionKind? kind,
    bool? confirmed,
    Map<String, MozeFieldEvidence>? evidence,
    List<MozeActionMaterial>? materials,
    String? sourceEventId,
    String? projectId,
  }) =>
      MozeActionDraft(
        id: id,
        workspace: workspace,
        rawText: rawText,
        receivedAtMs: receivedAtMs,
        tzOffsetMinutes: tzOffsetMinutes,
        title: title ?? this.title,
        startAtMs: startAtMs ?? this.startAtMs,
        endAtMs: endAtMs ?? this.endAtMs,
        location: location ?? this.location,
        counterpart: counterpart ?? this.counterpart,
        deadlineAtMs: deadlineAtMs ?? this.deadlineAtMs,
        bringItems: bringItems ?? this.bringItems,
        travelMinutes: travelMinutes ?? this.travelMinutes,
        prepMinutes: prepMinutes ?? this.prepMinutes,
        earlyArrivalMinutes: earlyArrivalMinutes ?? this.earlyArrivalMinutes,
        followUpCondition: followUpCondition ?? this.followUpCondition,
        followUpAtMs: followUpAtMs ?? this.followUpAtMs,
        followUpLeadingMinutes:
            followUpLeadingMinutes ?? this.followUpLeadingMinutes,
        forbidAutoSend: forbidAutoSend ?? this.forbidAutoSend,
        needsConfirm: needsConfirm ?? this.needsConfirm,
        selected: selected ?? this.selected,
        kind: kind ?? this.kind,
        confirmed: confirmed ?? this.confirmed,
        evidence: evidence ?? this.evidence,
        materials: materials ?? this.materials,
        sourceEventId: sourceEventId ?? this.sourceEventId,
        projectId: projectId ?? this.projectId,
      );

  Map<String, Object?> toJson() => {
        'id': id,
        'workspace': workspace,
        'rawText': rawText,
        'receivedAtMs': receivedAtMs,
        'tzOffsetMinutes': tzOffsetMinutes,
        'title': title,
        if (startAtMs != null) 'startAtMs': startAtMs,
        if (endAtMs != null) 'endAtMs': endAtMs,
        if (location != null) 'location': location,
        if (counterpart != null) 'counterpart': counterpart,
        if (deadlineAtMs != null) 'deadlineAtMs': deadlineAtMs,
        'bringItems': bringItems,
        if (travelMinutes != null) 'travelMinutes': travelMinutes,
        if (prepMinutes != null) 'prepMinutes': prepMinutes,
        if (earlyArrivalMinutes != null)
          'earlyArrivalMinutes': earlyArrivalMinutes,
        if (followUpCondition != null) 'followUpCondition': followUpCondition,
        if (followUpAtMs != null) 'followUpAtMs': followUpAtMs,
        if (followUpLeadingMinutes != null)
          'followUpLeadingMinutes': followUpLeadingMinutes,
        'forbidAutoSend': forbidAutoSend,
        'needsConfirm': needsConfirm,
        'selected': selected,
        'kind': kind.name,
        'confirmed': confirmed,
        'evidence': {for (final e in evidence.entries) e.key: e.value.toJson()},
        'materials': [
          for (final m in materials)
            {
              'id': m.id,
              'kind': m.kind,
              'title': m.title,
              'text': m.text,
              if (m.page != null) 'page': m.page,
              if (m.sourceEventId != null) 'sourceEventId': m.sourceEventId,
              if (m.path != null) 'path': m.path,
              if (m.mime != null) 'mime': m.mime,
              if (m.bytes != null) 'bytes': m.bytes,
              if (m.sha256 != null) 'sha256': m.sha256,
            }
        ],
        if (sourceEventId != null) 'sourceEventId': sourceEventId,
        if (projectId != null) 'projectId': projectId,
      };

  static MozeActionDraft? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final ws = raw['workspace'];
    final text = raw['rawText'];
    if (id is! String || ws is! String || text is! String) return null;
    final ev = <String, MozeFieldEvidence>{};
    if (raw['evidence'] is Map) {
      for (final e in (raw['evidence'] as Map).entries) {
        final parsed = MozeFieldEvidence.fromJson(e.value);
        if (parsed != null) ev['${e.key}'] = parsed;
      }
    }
    final mats = <MozeActionMaterial>[];
    if (raw['materials'] is List) {
      for (final r in raw['materials'] as List) {
        if (r is Map && r['id'] is String && r['text'] is String) {
          mats.add(MozeActionMaterial(
            id: r['id'] as String,
            kind: r['kind'] is String ? r['kind'] as String : 'text',
            title: r['title'] is String ? r['title'] as String : '',
            text: r['text'] as String,
            page: r['page'] is num ? (r['page'] as num).toInt() : null,
            sourceEventId: r['sourceEventId'] is String
                ? r['sourceEventId'] as String
                : null,
            path: r['path'] is String ? r['path'] as String : null,
            mime: r['mime'] is String ? r['mime'] as String : null,
            bytes: r['bytes'] is num ? (r['bytes'] as num).toInt() : null,
            sha256: r['sha256'] is String ? r['sha256'] as String : null,
          ));
        }
      }
    }
    int? mi(String k) => raw[k] is num ? (raw[k] as num).toInt() : null;
    return MozeActionDraft(
      id: id,
      workspace: ws,
      rawText: text,
      receivedAtMs: mi('receivedAtMs') ?? 0,
      tzOffsetMinutes: mi('tzOffsetMinutes') ?? 0,
      title: raw['title'] is String ? raw['title'] as String : '',
      startAtMs: mi('startAtMs'),
      endAtMs: mi('endAtMs'),
      location: raw['location'] is String ? raw['location'] as String : null,
      counterpart:
          raw['counterpart'] is String ? raw['counterpart'] as String : null,
      deadlineAtMs: mi('deadlineAtMs'),
      bringItems: raw['bringItems'] is List
          ? (raw['bringItems'] as List)
              .whereType<String>()
              .toList(growable: false)
          : const [],
      travelMinutes: mi('travelMinutes'),
      prepMinutes: mi('prepMinutes'),
      earlyArrivalMinutes: mi('earlyArrivalMinutes'),
      followUpCondition: raw['followUpCondition'] is String
          ? raw['followUpCondition'] as String
          : null,
      followUpAtMs: mi('followUpAtMs'),
      followUpLeadingMinutes: mi('followUpLeadingMinutes'),
      forbidAutoSend: raw['forbidAutoSend'] == true,
      needsConfirm: raw['needsConfirm'] == true,
      selected: raw['selected'] != false,
      kind: MozeActionKind.values.firstWhere(
        (k) => k.name == raw['kind'],
        orElse: () => MozeActionKind.schedule,
      ),
      confirmed: raw['confirmed'] == true,
      evidence: ev,
      materials: mats,
      sourceEventId: raw['sourceEventId'] is String
          ? raw['sourceEventId'] as String
          : null,
      projectId: raw['projectId'] is String ? raw['projectId'] as String : null,
    );
  }
}

int _cnNumber(String s) {
  const digits = {
    '零': 0,
    '一': 1,
    '二': 2,
    '两': 2,
    '三': 3,
    '四': 4,
    '五': 5,
    '六': 6,
    '七': 7,
    '八': 8,
    '九': 9,
  };
  final t = s.trim();
  final n = int.tryParse(t);
  if (n != null) return n;
  if (t == '十') return 10;
  if (t.contains('十')) {
    final parts = t.split('十');
    final tens = parts[0].isEmpty ? 1 : (digits[parts[0]] ?? 1);
    final ones =
        parts.length > 1 && parts[1].isNotEmpty ? (digits[parts[1]] ?? 0) : 0;
    return tens * 10 + ones;
  }
  return digits[t] ?? 0;
}

int _localEpoch(DateTime receivedAt, int tzOffsetMinutes, DateTime local) =>
    DateTime.utc(local.year, local.month, local.day, local.hour, local.minute)
        .millisecondsSinceEpoch -
    tzOffsetMinutes * 60000;

DateTime _localOf(int epochMs, int tzOffsetMinutes) =>
    DateTime.fromMillisecondsSinceEpoch(epochMs + tzOffsetMinutes * 60000,
        isUtc: true);

({int start, int end, bool ambiguous})? _parseTimes(
    String text, int receivedAtMs, int tzOffsetMinutes,
    {bool rolloverPastWeekday = true}) {
  final local = _localOf(receivedAtMs, tzOffsetMinutes);
  final timeRe = RegExp(
      r'(上午|早上|中午|下午|傍晚|晚上|晚上|凌晨|晚间)?\s*(\d{1,2}|[零一二两三四五六七八九十]{1,3})\s*(?:点|时|:)\s*(半|一刻|三刻|\d{1,2})?');
  final matches = timeRe.allMatches(text).where((m) {
    // Skip standalone durations like "35 分钟" and reminder clauses like
    // "两点提醒我" (those are conditional reminders, not meeting end times).
    final after = m.end < text.length ? text.substring(m.end) : '';
    if (after.startsWith('钟') || after.startsWith('分')) return false;
    final window = m.end < text.length
        ? text.substring(
            m.end, m.end + 6 > text.length ? text.length : m.end + 6)
        : '';
    if (window.contains('提醒')) return false;
    final before = m.start >= 3
        ? text.substring(m.start - 3, m.start)
        : text.substring(0, m.start);
    if (before.contains('提前')) return false;
    return true;
  }).toList();
  if (matches.isEmpty) return null;
  int hourOf(RegExpMatch m) {
    var h = _cnNumber(m.group(2)!);
    final period = m.group(1) ?? '';
    final minText = m.group(3) ?? '';
    if (minText == '半') h = h; // minute handled below
    if (period == '下午' || period == '傍晚' || period == '晚上' || period == '晚间') {
      if (h < 12) h += 12;
    } else if (period == '中午') {
      if (h < 11) h += 12;
    } else if (period == '凌晨') {
      if (h == 12) h = 0;
    } else if (period == '上午' || period == '早上') {
      if (h == 12) h = 0;
    }
    return h % 24;
  }

  int minuteOf(RegExpMatch m) {
    final t = m.group(3) ?? '';
    if (t == '半') return 30;
    if (t == '一刻') return 15;
    if (t == '三刻') return 45;
    final n = int.tryParse(t);
    return n ?? 0;
  }

  var startMatch = matches.first;
  // If a time lacks a period but another afternoon/evening hint exists, and
  // the bare hour is small (< 8), interpret it as afternoon/evening (e.g.
  // "下午三点...两点提醒我").
  final hasAfternoonHint = RegExp(r'下午|晚上|傍晚|晚间|中午').hasMatch(text);
  var ambiguous = false;
  int startHour = hourOf(startMatch);
  if ((startMatch.group(1) ?? '').isEmpty &&
      startHour >= 1 &&
      startHour <= 11 &&
      !hasAfternoonHint) {
    // A bare 1–11 hour is a real morning/afternoon ambiguity in shared text.
    ambiguous = true;
  }
  if ((startMatch.group(1) ?? '').isEmpty &&
      hasAfternoonHint &&
      startHour >= 1 &&
      startHour <= 7) {
    startHour += 12;
  }
  var startMinute = minuteOf(startMatch);
  // Date part.
  var day = local;
  final weekdays = ['一', '二', '三', '四', '五', '六', '日', '天'];
  final rel = RegExp(r'今天|明天|后天|大后天').firstMatch(text);
  if (rel != null) {
    final delta = rel.group(0) == '今天'
        ? 0
        : rel.group(0) == '明天'
            ? 1
            : rel.group(0) == '后天'
                ? 2
                : 3;
    day = DateTime.utc(local.year, local.month, local.day + delta);
  } else {
    final wd = RegExp(r'(?:下)?(?:周|星期|礼拜)([一二三四五六日天])').firstMatch(text);
    if (wd != null) {
      final target = weekdays.indexOf(wd.group(1)!) % 7 + 1;
      var delta = (target - local.weekday) % 7;
      final nextWeek = text.contains('下周') || text.contains('下星期');
      // "下周三" means Wednesday of the next Monday-based calendar week.
      // From Friday that is 5 days away, not 12.
      if (nextWeek) delta = (8 - local.weekday) + (target - 1);
      day = DateTime.utc(local.year, local.month, local.day + delta);
    } else {
      final md = RegExp(r'(\d{1,2})月(\d{1,2})[日号]?').firstMatch(text);
      if (md != null) {
        var m = int.parse(md.group(1)!);
        var d = int.parse(md.group(2)!);
        var y = local.year;
        if (m < local.month || (m == local.month && d < local.day)) y += 1;
        day = DateTime.utc(y, m, d);
      }
    }
  }
  var start = _localEpoch(local, tzOffsetMinutes,
      DateTime.utc(day.year, day.month, day.day, startHour, startMinute));
  // Same weekday already passed: interpret as next week unless "今天" is explicit.
  if (rolloverPastWeekday &&
      rel == null &&
      day.year == local.year &&
      day.month == local.month &&
      day.day == local.day &&
      start <= receivedAtMs &&
      !text.contains('今天')) {
    if (!text.contains('下周') && !text.contains('下星期')) ambiguous = true;
    start += 7 * 24 * 3600000;
  }
  int? endMs;
  if (matches.length >= 2) {
    var m2 = matches[1];
    var h2 = hourOf(m2);
    if ((m2.group(1) ?? '').isEmpty && hasAfternoonHint && h2 >= 1 && h2 <= 7) {
      // For a late-night range (23:00 to 1:00) keep 01:00 as next-day time.
      if (!(startHour >= 18 && h2 < startHour)) h2 += 12;
    }
    final min2 = minuteOf(m2);
    var end = _localEpoch(local, tzOffsetMinutes,
        DateTime.utc(day.year, day.month, day.day, h2, min2));
    if (end <= start) {
      // Cross-midnight.
      end += 24 * 60 * 60 * 1000;
    }
    endMs = end;
  }
  return (
    start: start,
    end: endMs ?? start + 60 * 60 * 1000,
    ambiguous: ambiguous,
  );
}

bool mozeHasPrimaryTimePhrase(String text) {
  final re = RegExp(
      r'(?:上午|早上|中午|下午|傍晚|晚上|凌晨|晚间)?\s*(?:\d{1,2}|[零一二两三四五六七八九十]{1,3})\s*(?:点|时|:)\s*(?:半|一刻|三刻|\d{1,2})?');
  for (final m in re.allMatches(text)) {
    final after = m.end < text.length ? text.substring(m.end) : '';
    final window = m.end < text.length
        ? text.substring(
            m.end, m.end + 6 > text.length ? text.length : m.end + 6)
        : '';
    if (after.startsWith('钟') || after.startsWith('分')) continue;
    if (window.contains('提醒')) continue;
    final before = m.start >= 3
        ? text.substring(m.start - 3, m.start)
        : text.substring(0, m.start);
    if (before.contains('提前')) continue;
    return true;
  }
  return false;
}

List<String> mozeSplitActionSegments(String raw) {
  final text = raw.trim();
  if (text.isEmpty) return const [];
  final lines = text
      .split(RegExp(r'[\n;；]+'))
      .map((s) => s.trim())
      .where((s) => s.isNotEmpty)
      .toList();
  final merged = <String>[];
  for (final line in lines) {
    if (merged.isNotEmpty && !mozeHasPrimaryTimePhrase(line)) {
      // Continuation/instruction line (travel, conditions) belongs to the
      // previous item rather than becoming a second item.
      merged[merged.length - 1] = merged.last + '，' + line;
    } else {
      merged.add(line);
    }
  }
  final out = <String>[];
  for (final line in merged) {
    final parts = line.split(RegExp(r'。\s*(?=然后|另外|还有|以及)'));
    if (parts.length > 1) {
      out.addAll(parts.where((s) => s.trim().isNotEmpty));
    } else {
      out.add(line);
    }
  }
  return out;
}

String? _findLocation(String text) {
  String cleanLoc(String raw) {
    var v = raw.trim();
    if (v.endsWith('楼')) v = v.replaceAll(RegExp(r'\s+'), '');
    return v;
  }

  final m1 = RegExp(
          r'去\s*([A-Za-z0-9\u4e00-\u9fa5 ]{1,20}?(?:楼|室|会议室|大厅|中心|公司|机场|车站|酒店))')
      .firstMatch(text);
  if (m1 != null) return cleanLoc(m1.group(1)!);
  final m2 = RegExp(
          r'在\s*([A-Za-z0-9\u4e00-\u9fa5 ]{1,20}?(?:楼|室|会议室|大厅|中心|公司|机场|车站|酒店))')
      .firstMatch(text);
  if (m2 != null) return cleanLoc(m2.group(1)!);
  return null;
}

MozeActionDraft? mozeParseActionDraftSegment(
  String segment, {
  required String workspace,
  required int receivedAtMs,
  required int tzOffsetMinutes,
  String materialId = 'mat_text',
  int? page,
  String? sourceEventId,
  String? id,
}) {
  final text = segment.trim();
  if (text.isEmpty) return null;
  final times = _parseTimes(text, receivedAtMs, tzOffsetMinutes);
  String? bring;
  final bringM = RegExp(r'(?:带上|带|携带)([^，。；;\n]+)').firstMatch(text);
  if (bringM != null) {
    final v = bringM.group(1)!.trim();
    if (v.isNotEmpty) bring = v;
  }
  int? early;
  final earlyM = RegExp(r'提前\s*(\d{1,3}|[零一二两三四五六七八九十]{1,3})\s*分钟(?:到|到达|抵达)?')
      .firstMatch(text);
  if (earlyM != null) {
    final n = _cnNumber(earlyM.group(1)!);
    if (n > 0 && n <= 240) early = n;
  }
  int? travel;
  final travelM = RegExp(
          r'(?:过去|路上|路程|通勤|开车|打车|过去要|需要)[^，。；\n]{0,8}?(\d{1,3}|[零一二两三四五六七八九十]{1,3})\s*分钟')
      .firstMatch(text);
  if (travelM != null) {
    final n = _cnNumber(travelM.group(1)!);
    if (n > 0 && n <= 600) travel = n;
  }
  if (travel == null) {
    final t2 =
        RegExp(r'(\d{1,3})\s*分钟[^，。；\n]{0,6}(?:到|路程|过去|通勤)').firstMatch(text);
    if (t2 != null) {
      final n = int.tryParse(t2.group(1)!) ?? 0;
      if (n > 0 && n <= 600) travel = n;
    }
  }
  int? prep;
  final prepM = RegExp(r'(?:准备|预留)\s*(\d{1,3})\s*分钟').firstMatch(text);
  if (prepM != null) {
    final n = int.tryParse(prepM.group(1)!) ?? 0;
    if (n > 0 && n <= 300) prep = n;
  }
  // Follow-up condition / reminder.
  String? followCond;
  int? followAt;
  int? followLeading;
  final condM =
      RegExp(r'(?:没收到|未收到|没有收到|没确认|未确认)([^，。；\n]*?(?:确认|回复|答复|到账|到达|回执))')
          .firstMatch(text);
  if (condM != null) {
    followCond = '未收到${condM.group(1)!.trim()}';
  } else if (RegExp(r'没收到|未收到|没有收到|未确认|没确认').hasMatch(text)) {
    followCond = text.trim();
  }
  final leadM = RegExp(r'提前\s*(\d{1,3})\s*分钟提醒').firstMatch(text);
  if (leadM != null) followLeading = int.tryParse(leadM.group(1)!) ?? 0;
  if (followCond != null && followLeading == null) {
    final remM = RegExp(
            r'(上午|下午|晚上|中午)?\s*(\d{1,2}|[零一二两三四五六七八九十]{1,3})\s*[点:：]\s*(半|\d{1,2})?\s*(?:提醒|提醒我)')
        .firstMatch(text);
    if (remM != null) {
      var h = _cnNumber(remM.group(2)!);
      final period = remM.group(1) ?? '';
      final minS = remM.group(3) ?? '';
      final minute = minS == '半' ? 30 : (int.tryParse(minS) ?? 0);
      if (period == '下午' || period == '晚上') {
        if (h < 12) h += 12;
      } else if (period.isEmpty && times != null) {
        final startLocal = _localOf(times.start, tzOffsetMinutes);
        if (startLocal.hour >= 12 && h >= 1 && h <= 7) h += 12;
      }
      final base = times != null
          ? _localOf(times.start, tzOffsetMinutes)
          : _localOf(receivedAtMs, tzOffsetMinutes);
      var at = _localEpoch(base, tzOffsetMinutes,
          DateTime.utc(base.year, base.month, base.day, h % 24, minute));
      if (times != null && at > times.start && h < 12) {
        at -= 12 * 60 * 60 * 1000;
      }
      followAt = at;
    }
  }
  final forbid = RegExp(r'不要替我|不要帮我|别替我|不要发消息|别发|不能外发|禁止发送').hasMatch(text);
  final location = _findLocation(text);
  String? counterpart;
  final cpM = RegExp(r'(供应商|客户|对方|老板|老师|医生|同事|快递员|物业)').firstMatch(text);
  if (cpM != null) counterpart = cpM.group(1);
  var title = '';
  if (RegExp(r'开会|会议|例会|meeting', caseSensitive: false).hasMatch(text)) {
    title = location != null ? '去${location}开会' : '开会';
  } else {
    title = text
        .replaceAll(RegExp(r'(?:周|星期|礼拜)[一二三四五六日天]'), '')
        .replaceAll(RegExp(r'今天|明天|后天|上午|下午|晚上|中午|凌晨'), '')
        .replaceAll(
            RegExp(r'\d{1,2}[:：点]\d{0,2}|[零一二两三四五六七八九十]{1,3}点(?:半)?'), '')
        .replaceAll(RegExp(r'提前[^，。；]*'), '')
        .replaceAll(RegExp(r'[，。；]+'), ' ')
        .trim();
    if (title.isEmpty) title = text;
    if (title.length > 28) title = title.substring(0, 28);
  }
  if (title.isEmpty) title = '待处理事项';
  final evidence = <String, MozeFieldEvidence>{
    'raw': MozeFieldEvidence(
        quote: text,
        start: 0,
        end: text.length,
        materialId: materialId,
        page: page),
  };
  final dateM = RegExp(
          r'(?:今天|明天|后天|大后天|(?:下)?(?:周|星期|礼拜)[一二三四五六日天]|\d{1,2}月\d{1,2}[日号]?)')
      .firstMatch(text);
  if (dateM != null) {
    evidence['start'] = MozeFieldEvidence(
        quote: dateM.group(0)!,
        start: dateM.start,
        end: dateM.end,
        materialId: materialId,
        page: page);
  }
  final timeM = RegExp(
          r'(?:上午|早上|中午|下午|傍晚|晚上|凌晨|晚间)?\s*(?:\d{1,2}|[零一二两三四五六七八九十]{1,3})\s*(?:点|时|:)\s*(?:半|一刻|三刻|\d{1,2})?')
      .firstMatch(text);
  if (timeM != null) {
    evidence['time'] = MozeFieldEvidence(
        quote: timeM.group(0)!.trim(),
        start: timeM.start,
        end: timeM.end,
        materialId: materialId,
        page: page);
  }
  if (location != null) {
    final i = text.indexOf(location);
    evidence['location'] = MozeFieldEvidence(
        quote: location,
        start: i,
        end: i + location.length,
        materialId: materialId,
        page: page);
  }
  if (bring != null) {
    final i = text.indexOf(bring);
    evidence['bring'] = MozeFieldEvidence(
        quote: bring,
        start: i,
        end: i + bring.length,
        materialId: materialId,
        page: page);
  }
  if (followCond != null) {
    final i = text.indexOf(followCond);
    evidence['followUp'] = MozeFieldEvidence(
        quote: followCond,
        start: i,
        end: i >= 0 ? i + followCond.length : -1,
        materialId: materialId,
        page: page);
  }
  if (travel != null) {
    final m = RegExp('($travel\\s*分钟)').firstMatch(text);
    evidence['travel'] = MozeFieldEvidence(
        quote: m?.group(0) ?? '$travel分钟',
        start: m?.start ?? -1,
        end: m?.end ?? -1,
        materialId: materialId,
        page: page);
  }
  final hasDate = dateM != null || times != null;
  final needsTimeConfirm = times?.ambiguous ?? false;
  return MozeActionDraft(
    id: id ?? 'act_${receivedAtMs}_${text.hashCode.abs()}',
    workspace: workspace,
    rawText: text,
    receivedAtMs: receivedAtMs,
    tzOffsetMinutes: tzOffsetMinutes,
    title: title,
    startAtMs: times?.start,
    endAtMs: times?.end,
    location: location,
    counterpart: counterpart,
    bringItems: bring != null ? [bring] : const [],
    travelMinutes: travel,
    prepMinutes: prep,
    earlyArrivalMinutes: early,
    followUpCondition: followCond,
    followUpAtMs: followAt,
    followUpLeadingMinutes: followLeading,
    forbidAutoSend: forbid,
    needsConfirm: !hasDate || needsTimeConfirm,
    kind: followCond != null && times == null
        ? MozeActionKind.followup
        : MozeActionKind.schedule,
    evidence: evidence,
    materials: [
      MozeActionMaterial(
        id: materialId,
        kind: 'text',
        title: 'Shared text',
        text: text,
        page: page,
        sourceEventId: sourceEventId,
      )
    ],
    sourceEventId: sourceEventId,
  );
}

List<MozeActionDraft> mozeParseActionDrafts(
  String raw, {
  required String workspace,
  required int receivedAtMs,
  required int tzOffsetMinutes,
  String? sourceEventId,
}) {
  final out = <MozeActionDraft>[];
  final segs = mozeSplitActionSegments(raw);
  for (var i = 0; i < segs.length; i++) {
    final d = mozeParseActionDraftSegment(
      segs[i],
      workspace: workspace,
      receivedAtMs: receivedAtMs,
      tzOffsetMinutes: tzOffsetMinutes,
      materialId: 'mat_${i + 1}',
      sourceEventId: sourceEventId,
      id: sourceEventId != null ? '${sourceEventId}_$i' : null,
    );
    if (d != null) out.add(d);
  }
  return out;
}

class MozeActionTimeline {
  const MozeActionTimeline({
    required this.arriveAtMs,
    required this.departAtMs,
    this.prepStartAtMs,
    this.followUpAtMs,
    this.followUpFixedClock = true,
  });
  final int arriveAtMs;
  final int departAtMs;
  final int? prepStartAtMs;
  final int? followUpAtMs;
  final bool followUpFixedClock;
}

MozeActionTimeline? mozeActionTimeline(MozeActionDraft d) {
  if (d.startAtMs == null) return null;
  final early = (d.earlyArrivalMinutes ?? 0) * 60000;
  final travel = (d.travelMinutes ?? 0) * 60000;
  final prep = (d.prepMinutes ?? 0) * 60000;
  final arrive = d.startAtMs! - early;
  final depart = arrive - travel;
  return MozeActionTimeline(
    arriveAtMs: arrive,
    departAtMs: depart,
    prepStartAtMs: prep > 0 ? depart - prep : null,
    followUpAtMs: d.followUpAtMs,
    followUpFixedClock: d.followUpAtMs != null,
  );
}

/// Voice/typing edit for the same draft ("改成四点，地点不变").
MozeActionDraft mozeApplyActionEdit(
  MozeActionDraft draft,
  String command, {
  int? nowMs,
  int? tzOffsetMinutes,
}) {
  final tz = tzOffsetMinutes ?? draft.tzOffsetMinutes;
  final text = command.trim();
  // Parse only the new time; reuse draft date unless the command has a date.
  final datePart =
      RegExp(r'(今天|明天|后天|大后天|(?:下)?(?:周|星期|礼拜)[一二三四五六日天]|\d{1,2}月\d{1,2}[日号]?)')
          .firstMatch(text);
  final baseDraft = draft.startAtMs != null
      ? draft.copyWith(startAtMs: draft.startAtMs, endAtMs: draft.endAtMs)
      : draft;
  int? newStart = baseDraft.startAtMs;
  int? newEnd = baseDraft.endAtMs;
  if (baseDraft.startAtMs != null) {
    final oldLocal = _localOf(baseDraft.startAtMs!, tz);
    final synthetic =
        '${oldLocal.year}-${oldLocal.month}-${oldLocal.day} ${datePart?.group(0) ?? ''}$text';
    final parsed = _parseTimes(synthetic, baseDraft.startAtMs!, tz,
        rolloverPastWeekday: false);
    if (parsed != null && parsed.start != baseDraft.startAtMs) {
      // Ensure the edit phrase really contained a time.
      final hasTime =
          RegExp(r'\d{1,2}[:：点时]|[零一二两三四五六七八九十]{1,3}点').hasMatch(text);
      if (hasTime) {
        final duration = (baseDraft.endAtMs ?? baseDraft.startAtMs! + 3600000) -
            baseDraft.startAtMs!;
        newStart = parsed.start;
        // Bare afternoon hour in a spoken correction ("改成四点") follows the
        // original meeting's afternoon context unless 上午/早上/凌晨 is said.
        if (oldLocal.hour >= 12 && !RegExp(r'上午|早上|凌晨').hasMatch(text)) {
          final parsedLocal = _localOf(newStart, tz);
          if (parsedLocal.hour < 12) {
            newStart += 12 * 3600000;
            if (parsedLocal.hour < 8) {
              // 4 -> 16; parsed 4 already; adding 12h covers it.
            }
          }
        }
        newEnd = newStart + duration;
      }
    }
  }
  // Update follow-up only when relative to departure/arrival ("提前X分钟").
  var followAt = baseDraft.followUpAtMs;
  if (baseDraft.followUpLeadingMinutes != null && newStart != null) {
    followAt = newStart - baseDraft.followUpLeadingMinutes! * 60000;
  }
  return baseDraft.copyWith(
    startAtMs: newStart,
    endAtMs: newEnd,
    followUpAtMs: followAt,
    title: baseDraft.title,
    location: text.contains('地点不变')
        ? baseDraft.location
        : _findLocation(text) ?? baseDraft.location,
  );
}

String mozeFormatLocalTime(int epochMs, int tzOffsetMinutes,
    {bool date = false}) {
  final l = _localOf(epochMs, tzOffsetMinutes);
  String two(int n) => n.toString().padLeft(2, '0');
  final hm = '${two(l.hour)}:${two(l.minute)}';
  return date ? '${l.month}/${l.day} $hm' : hm;
}

class MozeActionEditChange {
  const MozeActionEditChange(this.label, this.before, this.after,
      {this.unchanged = false});
  final String label;
  final String before;
  final String after;
  final bool unchanged;
}

List<MozeActionEditChange> mozeDescribeActionEdit(
    MozeActionDraft before, MozeActionDraft after, int tz) {
  final out = <MozeActionEditChange>[];
  if (before.startAtMs != null && after.startAtMs != null) {
    out.add(MozeActionEditChange(
        '开会',
        mozeFormatLocalTime(before.startAtMs!, tz),
        mozeFormatLocalTime(after.startAtMs!, tz)));
    final tb = mozeActionTimeline(before);
    final ta = mozeActionTimeline(after);
    if (tb != null && ta != null && before.travelMinutes != null) {
      out.add(MozeActionEditChange('出发', mozeFormatLocalTime(tb.departAtMs, tz),
          mozeFormatLocalTime(ta.departAtMs, tz)));
    }
  }
  if (before.followUpAtMs != null) {
    final unchanged = before.followUpAtMs == after.followUpAtMs;
    out.add(MozeActionEditChange(
        '跟进',
        mozeFormatLocalTime(before.followUpAtMs!, tz),
        mozeFormatLocalTime(after.followUpAtMs!, tz),
        unchanged: unchanged));
  }
  return out;
}

// ---------------------------------------------------------------- F2 schedule

enum MozeScheduleKind { fixed, todo, focus, prep, travel }

class MozeScheduleEvent {
  const MozeScheduleEvent({
    required this.id,
    required this.workspace,
    required this.title,
    required this.startAtMs,
    required this.endAtMs,
    this.allDay = false,
    this.kind = MozeScheduleKind.fixed,
    this.movable = false,
    this.locked = false,
    this.earlyArrivalMinutes = 0,
    this.travelMinutes = 0,
    this.prepMinutes = 0,
    this.earlyPrefId,
    this.prepPrefId,
    this.earlySourceLabel,
    this.prepSourceLabel,
    this.tzOffsetMinutes = 540,
    this.source = 'local',
    this.status = 'active',
    this.uid,
    this.rrule,
    this.reminders = const [],
    this.location,
    this.excludedOccurrenceStarts = const [],
    this.recurrenceSourceId,
    this.originalOccurrenceStartMs,
    this.projectId,
    this.deviceEventId,
    this.deviceCalendarId,
    this.deviceSyncedTitle,
    this.deviceSyncedStartAtMs,
    this.deviceSyncedEndAtMs,
    this.deviceSyncedLocation,
  });
  final String id;
  final String workspace;
  final String title;
  final int startAtMs;
  final int endAtMs;
  final bool allDay;
  final MozeScheduleKind kind;
  final bool movable;
  final bool locked;
  final int earlyArrivalMinutes;
  final int travelMinutes;
  final int prepMinutes;

  /// Stable preference identities that produced the arrival/preparation
  /// buffers. Kept with the confirmed event so provenance survives reloads
  /// and removal can offer an explicit recompute instead of silently changing
  /// an already confirmed arrangement.
  final String? earlyPrefId;
  final String? prepPrefId;
  final String? earlySourceLabel;
  final String? prepSourceLabel;
  final int tzOffsetMinutes;
  final String source; // local | device | ics
  final String status; // active | done | cancelled
  final String? uid;
  final String? rrule;
  final List<MozeScheduleReminder> reminders;
  final String? location;

  /// Single-occurrence overrides for recurring events: original start epoch ms
  /// values skipped on the master.
  final List<int> excludedOccurrenceStarts;

  /// If set, this event is one materialized exception of the master id.
  final String? recurrenceSourceId;
  final int? originalOccurrenceStartMs;

  /// Optional project scope used by project-level preferences.
  final String? projectId;

  /// Real OS calendar identity when this local event was explicitly written to
  /// (or mirrors) a device calendar; null means local-only.
  final String? deviceEventId;
  final String? deviceCalendarId;

  /// The exact fields last observed in / written to the device calendar.
  /// Before an explicit update these are compared with the live OS event so
  /// an external edit stops the old write instead of being overwritten.
  final String? deviceSyncedTitle;
  final int? deviceSyncedStartAtMs;
  final int? deviceSyncedEndAtMs;
  final String? deviceSyncedLocation;

  bool get active => status == 'active';
  bool get isRecurring => (rrule ?? '').trim().isNotEmpty;

  MozeScheduleEvent copyWith({
    String? title,
    int? startAtMs,
    int? endAtMs,
    bool? allDay,
    MozeScheduleKind? kind,
    bool? movable,
    bool? locked,
    int? earlyArrivalMinutes,
    int? travelMinutes,
    int? prepMinutes,
    String? earlyPrefId,
    String? prepPrefId,
    String? earlySourceLabel,
    String? prepSourceLabel,
    bool clearPreferenceLinks = false,
    int? tzOffsetMinutes,
    String? source,
    String? status,
    String? uid,
    String? rrule,
    bool clearRrule = false,
    List<MozeScheduleReminder>? reminders,
    String? location,
    List<int>? excludedOccurrenceStarts,
    String? recurrenceSourceId,
    int? originalOccurrenceStartMs,
    String? projectId,
    String? deviceEventId,
    String? deviceCalendarId,
    String? deviceSyncedTitle,
    int? deviceSyncedStartAtMs,
    int? deviceSyncedEndAtMs,
    String? deviceSyncedLocation,
    bool clearDeviceLink = false,
  }) =>
      MozeScheduleEvent(
        id: id,
        workspace: workspace,
        title: title ?? this.title,
        startAtMs: startAtMs ?? this.startAtMs,
        endAtMs: endAtMs ?? this.endAtMs,
        allDay: allDay ?? this.allDay,
        kind: kind ?? this.kind,
        movable: movable ?? this.movable,
        locked: locked ?? this.locked,
        earlyArrivalMinutes: earlyArrivalMinutes ?? this.earlyArrivalMinutes,
        travelMinutes: travelMinutes ?? this.travelMinutes,
        prepMinutes: prepMinutes ?? this.prepMinutes,
        earlyPrefId:
            earlyPrefId ?? (clearPreferenceLinks ? null : this.earlyPrefId),
        prepPrefId:
            prepPrefId ?? (clearPreferenceLinks ? null : this.prepPrefId),
        earlySourceLabel: earlySourceLabel ??
            (clearPreferenceLinks ? null : this.earlySourceLabel),
        prepSourceLabel: prepSourceLabel ??
            (clearPreferenceLinks ? null : this.prepSourceLabel),
        tzOffsetMinutes: tzOffsetMinutes ?? this.tzOffsetMinutes,
        source: source ?? this.source,
        status: status ?? this.status,
        uid: uid ?? this.uid,
        rrule: clearRrule ? null : (rrule ?? this.rrule),
        reminders: reminders ?? this.reminders,
        location: location ?? this.location,
        excludedOccurrenceStarts:
            excludedOccurrenceStarts ?? this.excludedOccurrenceStarts,
        recurrenceSourceId: recurrenceSourceId ?? this.recurrenceSourceId,
        originalOccurrenceStartMs:
            originalOccurrenceStartMs ?? this.originalOccurrenceStartMs,
        projectId: projectId ?? this.projectId,
        deviceEventId:
            clearDeviceLink ? null : (deviceEventId ?? this.deviceEventId),
        deviceCalendarId: clearDeviceLink
            ? null
            : (deviceCalendarId ?? this.deviceCalendarId),
        deviceSyncedTitle: clearDeviceLink
            ? null
            : (deviceSyncedTitle ?? this.deviceSyncedTitle),
        deviceSyncedStartAtMs: clearDeviceLink
            ? null
            : (deviceSyncedStartAtMs ?? this.deviceSyncedStartAtMs),
        deviceSyncedEndAtMs: clearDeviceLink
            ? null
            : (deviceSyncedEndAtMs ?? this.deviceSyncedEndAtMs),
        deviceSyncedLocation: clearDeviceLink
            ? null
            : (deviceSyncedLocation ?? this.deviceSyncedLocation),
      );

  Map<String, Object?> toJson() => {
        'id': id,
        'workspace': workspace,
        'title': title,
        'startAtMs': startAtMs,
        'endAtMs': endAtMs,
        'allDay': allDay,
        'kind': kind.name,
        'movable': movable,
        'locked': locked,
        'earlyArrivalMinutes': earlyArrivalMinutes,
        'travelMinutes': travelMinutes,
        'prepMinutes': prepMinutes,
        if (earlyPrefId != null) 'earlyPrefId': earlyPrefId,
        if (prepPrefId != null) 'prepPrefId': prepPrefId,
        if (earlySourceLabel != null) 'earlySourceLabel': earlySourceLabel,
        if (prepSourceLabel != null) 'prepSourceLabel': prepSourceLabel,
        'tzOffsetMinutes': tzOffsetMinutes,
        'source': source,
        'status': status,
        if (uid != null) 'uid': uid,
        if (rrule != null) 'rrule': rrule,
        'reminders': [for (final r in reminders) r.toJson()],
        if (location != null) 'location': location,
        if (excludedOccurrenceStarts.isNotEmpty)
          'excludedOccurrenceStarts': excludedOccurrenceStarts,
        if (recurrenceSourceId != null)
          'recurrenceSourceId': recurrenceSourceId,
        if (originalOccurrenceStartMs != null)
          'originalOccurrenceStartMs': originalOccurrenceStartMs,
        if (projectId != null) 'projectId': projectId,
        if (deviceEventId != null) 'deviceEventId': deviceEventId,
        if (deviceCalendarId != null) 'deviceCalendarId': deviceCalendarId,
        if (deviceSyncedTitle != null) 'deviceSyncedTitle': deviceSyncedTitle,
        if (deviceSyncedStartAtMs != null)
          'deviceSyncedStartAtMs': deviceSyncedStartAtMs,
        if (deviceSyncedEndAtMs != null)
          'deviceSyncedEndAtMs': deviceSyncedEndAtMs,
        if (deviceSyncedLocation != null)
          'deviceSyncedLocation': deviceSyncedLocation,
      };

  static MozeScheduleEvent? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final ws = raw['workspace'];
    if (id is! String || ws is! String) return null;
    int mi(String k) => raw[k] is num ? (raw[k] as num).toInt() : 0;
    return MozeScheduleEvent(
      id: id,
      workspace: ws,
      title: raw['title'] is String ? raw['title'] as String : '',
      startAtMs: mi('startAtMs'),
      endAtMs: mi('endAtMs'),
      allDay: raw['allDay'] == true,
      kind: MozeScheduleKind.values.firstWhere((k) => k.name == raw['kind'],
          orElse: () => MozeScheduleKind.fixed),
      movable: raw['movable'] == true,
      locked: raw['locked'] == true,
      earlyArrivalMinutes: mi('earlyArrivalMinutes'),
      travelMinutes: mi('travelMinutes'),
      prepMinutes: mi('prepMinutes'),
      earlyPrefId:
          raw['earlyPrefId'] is String ? raw['earlyPrefId'] as String : null,
      prepPrefId:
          raw['prepPrefId'] is String ? raw['prepPrefId'] as String : null,
      earlySourceLabel: raw['earlySourceLabel'] is String
          ? raw['earlySourceLabel'] as String
          : null,
      prepSourceLabel: raw['prepSourceLabel'] is String
          ? raw['prepSourceLabel'] as String
          : null,
      tzOffsetMinutes: raw['tzOffsetMinutes'] is num
          ? (raw['tzOffsetMinutes'] as num).toInt()
          : 540,
      source: raw['source'] is String ? raw['source'] as String : 'local',
      status: raw['status'] is String ? raw['status'] as String : 'active',
      uid: raw['uid'] is String ? raw['uid'] as String : null,
      rrule: raw['rrule'] is String ? raw['rrule'] as String : null,
      reminders: raw['reminders'] is List
          ? (raw['reminders'] as List)
              .map(MozeScheduleReminder.fromJson)
              .whereType<MozeScheduleReminder>()
              .toList(growable: false)
          : const [],
      location: raw['location'] is String ? raw['location'] as String : null,
      excludedOccurrenceStarts: raw['excludedOccurrenceStarts'] is List
          ? (raw['excludedOccurrenceStarts'] as List)
              .whereType<num>()
              .map((n) => n.toInt())
              .toList(growable: false)
          : const [],
      recurrenceSourceId: raw['recurrenceSourceId'] is String
          ? raw['recurrenceSourceId'] as String
          : null,
      originalOccurrenceStartMs: raw['originalOccurrenceStartMs'] is num
          ? (raw['originalOccurrenceStartMs'] as num).toInt()
          : null,
      projectId: raw['projectId'] is String ? raw['projectId'] as String : null,
      deviceEventId: raw['deviceEventId'] is String
          ? raw['deviceEventId'] as String
          : null,
      deviceCalendarId: raw['deviceCalendarId'] is String
          ? raw['deviceCalendarId'] as String
          : null,
      deviceSyncedTitle: raw['deviceSyncedTitle'] is String
          ? raw['deviceSyncedTitle'] as String
          : null,
      deviceSyncedStartAtMs: raw['deviceSyncedStartAtMs'] is num
          ? (raw['deviceSyncedStartAtMs'] as num).toInt()
          : null,
      deviceSyncedEndAtMs: raw['deviceSyncedEndAtMs'] is num
          ? (raw['deviceSyncedEndAtMs'] as num).toInt()
          : null,
      deviceSyncedLocation: raw['deviceSyncedLocation'] is String
          ? raw['deviceSyncedLocation'] as String
          : null,
    );
  }
}

class MozeScheduleReminder {
  const MozeScheduleReminder({
    required this.id,
    required this.atMs,
    required this.kind,
    required this.label,
    this.fixedClock = true,
    this.active = true,
  });
  final String id;
  final int atMs;
  final String kind; // depart | arrive | followup | custom
  final String label;
  final bool fixedClock;
  final bool active;
  Map<String, Object?> toJson() => {
        'id': id,
        'atMs': atMs,
        'kind': kind,
        'label': label,
        'fixedClock': fixedClock,
        'active': active
      };
  static MozeScheduleReminder? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    if (id is! String || raw['atMs'] is! num) return null;
    return MozeScheduleReminder(
      id: id,
      atMs: (raw['atMs'] as num).toInt(),
      kind: raw['kind'] is String ? raw['kind'] as String : 'custom',
      label: raw['label'] is String ? raw['label'] as String : '',
      fixedClock: raw['fixedClock'] != false,
      active: raw['active'] != false,
    );
  }
}

/// Occupied intervals including prepare, travel and early arrival.
List<({int start, int end})> mozeScheduleBlocks(MozeScheduleEvent e) {
  final blocks = <({int start, int end})>[];
  final prepared = e.startAtMs -
      (e.earlyArrivalMinutes + e.travelMinutes + e.prepMinutes) * 60000;
  final travelStart =
      e.startAtMs - (e.earlyArrivalMinutes + e.travelMinutes) * 60000;
  if (e.prepMinutes > 0) blocks.add((start: prepared, end: travelStart));
  if (e.travelMinutes > 0)
    blocks.add(
        (start: travelStart, end: e.startAtMs - e.earlyArrivalMinutes * 60000));
  blocks.add((start: e.startAtMs, end: e.endAtMs));
  return blocks;
}

bool _overlap(int a1, int a2, int b1, int b2) => a1 < b2 && b1 < a2;

class MozeScheduleConflict {
  const MozeScheduleConflict({
    required this.eventId,
    required this.blockerId,
    required this.kind,
    required this.overlapStartMs,
    required this.overlapEndMs,
    required this.message,
  });
  final String eventId;
  final String blockerId;
  final String kind; // direct | travel | prep
  final int overlapStartMs;
  final int overlapEndMs;
  final String message;
}

List<MozeScheduleConflict> mozeDetectScheduleConflicts(
  MozeScheduleEvent event,
  Iterable<MozeScheduleEvent> others,
) {
  final out = <MozeScheduleConflict>[];
  final own = mozeScheduleBlocks(event);
  final eventBaseId = event.id.split('#occ#').first;
  final ownStart = own.map((b) => b.start).reduce((a, b) => a < b ? a : b);
  final ownEnd = own.map((b) => b.end).reduce((a, b) => a > b ? a : b);
  final candidates = others
      .where((other) =>
          other.id != event.id &&
          other.id != eventBaseId &&
          other.id != event.recurrenceSourceId &&
          other.workspace == event.workspace &&
          other.active)
      .toList(growable: false);
  // Recurring events are expanded around the target so conflicts on later
  // occurrences are never missed by comparing only the master DTSTART.
  final expanded = mozeEffectiveOccurrences(
    candidates,
    fromMs: ownStart - 24 * 3600 * 1000,
    toMs: ownEnd + 24 * 3600 * 1000,
    max: 500,
  );
  for (final other in expanded) {
    if (other.id == event.id || other.id == eventBaseId) continue;
    final blocks = mozeScheduleBlocks(other);
    for (final a in own) {
      for (final b in blocks) {
        if (_overlap(a.start, a.end, b.start, b.end)) {
          final isDirect =
              a.start == event.startAtMs && b.start == other.startAtMs;
          final kind = isDirect
              ? 'direct'
              : (a.end <= event.startAtMs ? 'travel' : 'prep');
          final overlapStart = a.start > b.start ? a.start : b.start;
          final overlapEnd = a.end < b.end ? a.end : b.end;
          out.add(MozeScheduleConflict(
            eventId: event.id,
            blockerId: other.id,
            kind: kind,
            overlapStartMs: overlapStart,
            overlapEndMs: overlapEnd,
            message: kind == 'travel'
                ? '冲突发生在路上（${other.title} 与路程/提前区间重叠）'
                : kind == 'prep'
                    ? '冲突发生在准备时间（${other.title}）'
                    : '与 ${other.title} 时间直接重叠',
          ));
          break;
        }
      }
    }
  }
  return out;
}

class MozeScheduleCandidate {
  const MozeScheduleCandidate(this.startAtMs, this.endAtMs, {this.label = ''});
  final int startAtMs;
  final int endAtMs;
  final String label;
}

/// Returns up to two concrete options that avoid all busy blocks (fixed and
/// movable events both count as busy until the user chooses what to move).
({
  List<MozeScheduleCandidate> options,
  List<String> conflicts,
  List<String> movableIds
}) mozeFindAlternativeSlots({
  required MozeScheduleEvent event,
  required Iterable<MozeScheduleEvent> others,
  required int windowStartMs,
  required int windowEndMs,
  int maxOptions = 2,
  int stepMinutes = 15,
}) {
  final duration = event.endAtMs - event.startAtMs;
  final bufferBefore =
      (event.earlyArrivalMinutes + event.travelMinutes + event.prepMinutes) *
          60000;
  final busy = <({int start, int end})>[];
  final movableIds = <String>[];
  final eventBaseId = event.id.split('#occ#').first;
  final expandedOthers = mozeEffectiveOccurrences(
    others.where((o) =>
        o.id != event.id &&
        o.id != eventBaseId &&
        o.id != event.recurrenceSourceId &&
        o.workspace == event.workspace &&
        o.active),
    fromMs: windowStartMs - 24 * 3600 * 1000,
    toMs: windowEndMs + 24 * 3600 * 1000,
    max: 600,
  );
  for (final o in expandedOthers) {
    if (!o.active) continue;
    busy.addAll(mozeScheduleBlocks(o));
    if (o.movable && !o.locked) movableIds.add(o.id);
  }
  bool clear(int start) {
    final blockStart = start - bufferBefore;
    final blockEnd = start + duration;
    if (blockStart < windowStartMs || blockEnd > windowEndMs) return false;
    for (final b in busy) {
      if (_overlap(blockStart, blockEnd, b.start, b.end)) return false;
    }
    return true;
  }

  final options = <MozeScheduleCandidate>[];
  final step = stepMinutes * 60000;
  var t = ((windowStartMs + bufferBefore + step - 1) ~/ step) * step;
  while (t + duration <= windowEndMs && options.length < maxOptions) {
    if (clear(t)) {
      options.add(MozeScheduleCandidate(t, t + duration));
      // Keep looking for a genuinely different option separated by 30 min.
      t += duration + 30 * 60000;
    } else {
      t += step;
    }
  }
  final conflicts = <String>[];
  if (options.isEmpty) {
    if (movableIds.isEmpty) {
      conflicts.add('窗口内没有可用空位，且没有可移动的安排');
    } else {
      conflicts.add('窗口内没有可用空位；可调整:${movableIds.join(", ")}');
    }
  }
  return (options: options, conflicts: conflicts, movableIds: movableIds);
}

class MozeReschedulePlan {
  const MozeReschedulePlan({
    required this.eventId,
    required this.oldEvent,
    required this.newEvent,
    required this.oldDepartMs,
    required this.newDepartMs,
    required this.changedReminders,
    required this.unchangedReminders,
    required this.remainingConflicts,
  });
  final String eventId;
  final MozeScheduleEvent oldEvent;
  final MozeScheduleEvent newEvent;
  final int? oldDepartMs;
  final int? newDepartMs;
  final List<MozeScheduleReminder> changedReminders;
  final List<MozeScheduleReminder> unchangedReminders;
  final List<MozeScheduleConflict> remainingConflicts;
}

MozeReschedulePlan mozePlanReschedule({
  required MozeScheduleEvent event,
  required int newStartAtMs,
  required Iterable<MozeScheduleEvent> others,
}) {
  final duration = event.endAtMs - event.startAtMs;
  final newEvent =
      event.copyWith(startAtMs: newStartAtMs, endAtMs: newStartAtMs + duration);
  final oldTl = mozeScheduleBlocks(event);
  final newTl = mozeScheduleBlocks(newEvent);
  final oldTravel = event.travelMinutes > 0
      ? (oldTl.length > 1 ? oldTl[oldTl.length - 2].start : null)
      : oldTl.first.start;
  final newTravel = event.travelMinutes > 0
      ? (newTl.length > 1 ? newTl[newTl.length - 2].start : null)
      : newTl.first.start;
  final changed = <MozeScheduleReminder>[];
  final unchanged = <MozeScheduleReminder>[];
  for (final r in event.reminders) {
    final reminder = r;
    final related = !reminder.fixedClock ||
        reminder.kind == 'depart' ||
        reminder.kind == 'arrive';
    if (related && reminder.kind != 'followup') {
      final delta = newStartAtMs - event.startAtMs;
      changed.add(MozeScheduleReminder(
        id: reminder.id,
        atMs: reminder.atMs + delta,
        kind: reminder.kind,
        label: reminder.label,
        fixedClock: reminder.fixedClock,
        active: reminder.active,
      ));
    } else {
      unchanged.add(reminder);
    }
  }
  final othersList =
      others.where((o) => o.id != event.id).toList(growable: false);
  return MozeReschedulePlan(
    eventId: event.id,
    oldEvent: event,
    newEvent: newEvent,
    oldDepartMs: oldTravel,
    newDepartMs: newTravel,
    changedReminders: changed,
    unchangedReminders: unchanged,
    remainingConflicts: mozeDetectScheduleConflicts(newEvent, othersList),
  );
}

/// Single source of truth for schedule preview, conflict checks and final save.
/// The caller resolves preferences once (early arrival / preparation time) and
/// passes the exact values here so preview and stored event cannot disagree.
MozeScheduleEvent mozeBuildScheduleEventFromDraft({
  required MozeActionDraft draft,
  required MozeActionKind kind,
  required int nowMs,
  required int earlyArrivalMinutes,
  required int prepMinutes,
  String eventIdPrefix = 'ev_',
  String source = 'local',
  String? locationOverride,
  String? projectId,
}) {
  final hasStart = draft.startAtMs != null;
  final start = draft.startAtMs ?? draft.deadlineAtMs ?? (nowMs + 3600000);
  final duration = (draft.endAtMs != null && draft.startAtMs != null)
      ? draft.endAtMs! - draft.startAtMs!
      : 3600000;
  final travel = draft.travelMinutes ?? 0;
  final reminders = <MozeScheduleReminder>[];
  if (hasStart && travel > 0) {
    final depart = start - earlyArrivalMinutes * 60000 - travel * 60000;
    reminders.add(MozeScheduleReminder(
      id: 'depart_${draft.id}',
      atMs: depart,
      kind: 'depart',
      label: travel > 0 ? '出发提醒' : '到场提醒',
      fixedClock: false,
    ));
  }
  if (hasStart && prepMinutes > 0) {
    final prepAt = start -
        earlyArrivalMinutes * 60000 -
        travel * 60000 -
        prepMinutes * 60000;
    reminders.add(MozeScheduleReminder(
      id: 'prep_${draft.id}',
      atMs: prepAt,
      kind: 'prep',
      label: '准备提醒',
      fixedClock: false,
    ));
  }
  if (draft.followUpAtMs != null) {
    reminders.add(MozeScheduleReminder(
      id: 'follow_${draft.id}',
      atMs: draft.followUpAtMs!,
      kind: 'followup',
      label: draft.followUpCondition == null
          ? '条件跟进'
          : '条件跟进：${draft.followUpCondition}',
      fixedClock: true,
    ));
  }
  return MozeScheduleEvent(
    id: '$eventIdPrefix${draft.id}',
    workspace: draft.workspace,
    title: draft.title,
    startAtMs: hasStart ? start : nowMs + 3600000,
    endAtMs: hasStart ? start + duration : nowMs + 7200000,
    kind: kind == MozeActionKind.todo
        ? MozeScheduleKind.todo
        : MozeScheduleKind.fixed,
    movable: kind == MozeActionKind.todo,
    locked: kind != MozeActionKind.todo,
    earlyArrivalMinutes: earlyArrivalMinutes,
    travelMinutes: travel,
    prepMinutes: prepMinutes,
    tzOffsetMinutes: draft.tzOffsetMinutes,
    source: source,
    location: locationOverride ?? draft.location,
    projectId: projectId,
    reminders: reminders,
  );
}

int? _parseUntilMs(String? raw, {int tzOffsetMinutes = 0}) {
  if (raw == null || raw.trim().isEmpty) return null;
  final m = RegExp(r'^(\d{4})(\d{2})(\d{2})(?:T(\d{2})(\d{2})(\d{2})?(Z)?)?$')
      .firstMatch(raw.trim());
  if (m == null) return null;
  final y = int.parse(m.group(1)!),
      mo = int.parse(m.group(2)!),
      d = int.parse(m.group(3)!);
  final hh = int.tryParse(m.group(4) ?? '') ?? 23;
  final mm = int.tryParse(m.group(5) ?? '') ?? 59;
  final ss = int.tryParse(m.group(6) ?? '') ?? 59;
  final utcMs = DateTime.utc(y, mo, d, hh, mm, ss).millisecondsSinceEpoch;
  // RFC 5545: a floating UNTIL is interpreted in the event's local time.
  return m.group(7) == 'Z' ? utcMs : utcMs - tzOffsetMinutes * 60000;
}

const _weekdayCodes = ['MO', 'TU', 'WE', 'TH', 'FR', 'SA', 'SU'];
const _weekdayLabels = ['MO', 'TU', 'WE', 'TH', 'FR', 'SA', 'SU'];

/// Editable, bounded subset of RFC 5545 RRULE used by the local recurrence
/// editor. Keeping parsing/formatting in the pure model lets the preview, the
/// final save path and platform bridges share exactly the same rule identity.
class MozeRecurrenceSpec {
  const MozeRecurrenceSpec({
    required this.freq,
    this.interval = 1,
    this.weekdays = const <int>[],
    this.count,
    this.untilMs,
  });

  /// DAILY, WEEKLY, MONTHLY or YEARLY.
  final String freq;
  final int interval;

  /// DateTime.weekday values (1 = Monday … 7 = Sunday).
  final List<int> weekdays;
  final int? count;
  final int? untilMs;

  bool get isWeekly => freq == 'WEEKLY';

  MozeRecurrenceSpec copyWith({
    String? freq,
    int? interval,
    List<int>? weekdays,
    int? count,
    bool clearCount = false,
    int? untilMs,
    bool clearUntil = false,
  }) =>
      MozeRecurrenceSpec(
        freq: freq ?? this.freq,
        interval: interval ?? this.interval,
        weekdays: weekdays ?? this.weekdays,
        count: clearCount ? null : (count ?? this.count),
        untilMs: clearUntil ? null : (untilMs ?? this.untilMs),
      );

  /// Converts a floating local UNTIL to RFC 5545 basic format. The shared
  /// `mozeOccurrences` interpreter reads a floating UNTIL in the event timezone.
  String toRrule({required int tzOffsetMinutes}) {
    final out = <String>[
      'FREQ=${freq.toUpperCase()}',
      if (interval != 1) 'INTERVAL=$interval',
    ];
    if (isWeekly && weekdays.isNotEmpty) {
      final sorted = weekdays.toSet().toList()..sort();
      out.add(
        'BYDAY=${sorted.map((day) => _weekdayLabels[day - 1]).join(',')}',
      );
    }
    if (count != null) out.add('COUNT=$count');
    if (untilMs != null) {
      final local = DateTime.fromMillisecondsSinceEpoch(
        untilMs! + tzOffsetMinutes * 60000,
        isUtc: true,
      );
      String two(int value) => value.toString().padLeft(2, '0');
      out.add(
        'UNTIL=${local.year.toString().padLeft(4, '0')}'
        '${two(local.month)}${two(local.day)}T'
        '${two(local.hour)}${two(local.minute)}${two(local.second)}',
      );
    }
    return out.join(';');
  }

  static MozeRecurrenceSpec? tryParse(
    String? raw, {
    required int tzOffsetMinutes,
  }) {
    if (raw == null || raw.trim().isEmpty) return null;
    final parts = <String, String>{};
    for (final segment in raw.split(';')) {
      final index = segment.indexOf('=');
      if (index <= 0) continue;
      parts[segment.substring(0, index).trim().toUpperCase()] =
          segment.substring(index + 1).trim();
    }
    final freq = (parts['FREQ'] ?? '').toUpperCase();
    if (!const {'DAILY', 'WEEKLY', 'MONTHLY', 'YEARLY'}.contains(freq)) {
      return null;
    }
    final interval = (int.tryParse(parts['INTERVAL'] ?? '') ?? 1).clamp(1, 366);
    final weekdays = <int>[];
    for (final code in (parts['BYDAY'] ?? '').split(',')) {
      final index = _weekdayCodes.indexOf(code.trim().toUpperCase());
      if (index >= 0) weekdays.add(index + 1);
    }
    final count = int.tryParse(parts['COUNT'] ?? '');
    final untilMs = _parseUntilMs(
      parts['UNTIL'],
      tzOffsetMinutes: tzOffsetMinutes,
    );
    return MozeRecurrenceSpec(
      freq: freq,
      interval: interval,
      weekdays: List<int>.unmodifiable(weekdays.toSet().toList()..sort()),
      count: count != null && count > 0 && count <= 999 ? count : null,
      untilMs: untilMs,
    );
  }
}

String? mozeValidateRecurrenceSpec(
  MozeRecurrenceSpec spec, {
  required int startAtMs,
}) {
  if (!const {'DAILY', 'WEEKLY', 'MONTHLY', 'YEARLY'}.contains(spec.freq)) {
    return '不支持的重复频率';
  }
  if (spec.interval < 1 || spec.interval > 366) {
    return '重复间隔需在 1 到 366 之间';
  }
  if (spec.freq == 'WEEKLY' && spec.weekdays.isEmpty) {
    return '每周重复至少选择一天';
  }
  if (spec.count != null) {
    if (spec.count! < 1 || spec.count! > 999) {
      return '重复次数需在 1 到 999 之间';
    }
    if (spec.count == 1) {
      return '仅重复 1 次没有意义，请选择不重复或增加次数';
    }
  }
  if (spec.untilMs != null && spec.untilMs! < startAtMs) {
    return '结束日期不能早于开始时间';
  }
  if (spec.count != null && spec.untilMs != null) {
    return '“重复次数”和“结束日期”只能选择一种';
  }
  return null;
}

/// Expands one recurring event into concrete occurrences inside [fromMs,toMs].
/// Supports FREQ=DAILY/WEEKLY/MONTHLY, INTERVAL, COUNT, UNTIL, BYDAY and
/// EXDATE single-occurrence exclusions. Uses the event's timezone offset to
/// keep the local wall-clock time stable. Pure and bounded.
List<MozeScheduleEvent> mozeOccurrences(
  MozeScheduleEvent event, {
  required int fromMs,
  required int toMs,
  int max = 200,
}) {
  if (!event.active || toMs <= fromMs || max <= 0) return const [];
  if (event.recurrenceSourceId != null) {
    return (event.startAtMs < toMs && event.endAtMs > fromMs)
        ? [event]
        : const [];
  }
  if (!event.isRecurring) {
    return (event.startAtMs < toMs && event.endAtMs > fromMs)
        ? [event]
        : const [];
  }
  final parts = <String, String>{};
  for (final seg in event.rrule!.split(';')) {
    final i = seg.indexOf('=');
    if (i > 0)
      parts[seg.substring(0, i).trim().toUpperCase()] =
          seg.substring(i + 1).trim();
  }
  final freq = (parts['FREQ'] ?? '').toUpperCase();
  final interval = (int.tryParse(parts['INTERVAL'] ?? '') ?? 1).clamp(1, 366);
  final countLimit = int.tryParse(parts['COUNT'] ?? '');
  final untilMs =
      _parseUntilMs(parts['UNTIL'], tzOffsetMinutes: event.tzOffsetMinutes);
  final byDay = (parts['BYDAY'] ?? '')
      .split(',')
      .map((s) => s.trim().toUpperCase())
      .where(_weekdayCodes.contains)
      .toSet();
  final tz = event.tzOffsetMinutes * 60000;
  final duration = event.endAtMs - event.startAtMs;
  final excluded = event.excludedOccurrenceStarts.toSet();
  DateTime localOf(int epochMs) =>
      DateTime.fromMillisecondsSinceEpoch(epochMs + tz, isUtc: true);
  int epochOf(DateTime local) => local.millisecondsSinceEpoch - tz;
  final startLocal = localOf(event.startAtMs);
  final out = <MozeScheduleEvent>[];
  var generated = 0;
  void addOccurrence(int startMs) {
    generated++;
    if (excluded.contains(startMs)) return;
    if (untilMs != null && startMs > untilMs) return;
    final endMs = startMs + duration;
    if (startMs < toMs && endMs > fromMs) {
      final delta = startMs - event.startAtMs;
      final reminders = [
        for (final r in event.reminders)
          // A fixed-clock reminder belongs to the original occurrence only;
          // repeating its absolute timestamp for later instances would send
          // duplicate/stale notifications.
          if (!r.fixedClock || startMs == event.startAtMs)
            MozeScheduleReminder(
              id: r.id,
              atMs: r.fixedClock ? r.atMs : r.atMs + delta,
              kind: r.kind,
              label: r.label,
              fixedClock: r.fixedClock,
              active: r.active,
            ),
      ];
      out.add(MozeScheduleEvent(
        id: '${event.id}#occ#$startMs',
        workspace: event.workspace,
        title: event.title,
        startAtMs: startMs,
        endAtMs: endMs,
        allDay: event.allDay,
        kind: event.kind,
        movable: event.movable,
        locked: event.locked,
        earlyArrivalMinutes: event.earlyArrivalMinutes,
        travelMinutes: event.travelMinutes,
        prepMinutes: event.prepMinutes,
        earlyPrefId: event.earlyPrefId,
        prepPrefId: event.prepPrefId,
        earlySourceLabel: event.earlySourceLabel,
        prepSourceLabel: event.prepSourceLabel,
        tzOffsetMinutes: event.tzOffsetMinutes,
        source: event.source,
        status: event.status,
        uid: event.uid,
        rrule: event.rrule,
        reminders: reminders,
        location: event.location,
        projectId: event.projectId,
      ));
    }
  }

  // Emit DTSTART even if before fromMs to keep COUNT semantics deterministic.
  // A generous safety cap still lets multi-year daily/weekly series reach the
  // requested window instead of stopping near the original start.
  final hardLimit = max * 8 + 20000;
  var iterations = 0;
  if (freq == 'DAILY') {
    var cur = startLocal;
    while (iterations++ < hardLimit) {
      if (countLimit != null && generated >= countLimit) break;
      final startMs = epochOf(cur);
      if (untilMs != null && startMs > untilMs) break;
      if (startMs >= toMs) break;
      addOccurrence(startMs);
      cur = DateTime.utc(cur.year, cur.month, cur.day + interval, cur.hour,
          cur.minute, cur.second, cur.millisecond);
      if (out.length >= max) break;
    }
  } else if (freq == 'WEEKLY') {
    final allowed =
        byDay.isEmpty ? {_weekdayCodes[startLocal.weekday - 1]} : byDay;
    var dayCursor = DateTime.utc(
        startLocal.year,
        startLocal.month,
        startLocal.day,
        startLocal.hour,
        startLocal.minute,
        startLocal.second,
        startLocal.millisecond);
    final anchorMonday = DateTime.utc(
      startLocal.year,
      startLocal.month,
      startLocal.day - (startLocal.weekday - 1),
    );
    while (iterations++ < hardLimit) {
      if (countLimit != null && generated >= countLimit) break;
      final code = _weekdayCodes[dayCursor.weekday - 1];
      final cursorMonday = DateTime.utc(
        dayCursor.year,
        dayCursor.month,
        dayCursor.day - (dayCursor.weekday - 1),
      );
      final weekDiff = cursorMonday.difference(anchorMonday).inDays ~/ 7;
      final weekIndex = weekDiff < 0 ? 0 : weekDiff;
      final inWeek = weekIndex % interval == 0;
      final startMs = epochOf(dayCursor);
      if (untilMs != null && startMs > untilMs) break;
      if (startMs >= toMs) break;
      if (startMs >= event.startAtMs && inWeek && allowed.contains(code)) {
        addOccurrence(startMs);
      }
      dayCursor = DateTime.utc(
          dayCursor.year,
          dayCursor.month,
          dayCursor.day + 1,
          dayCursor.hour,
          dayCursor.minute,
          dayCursor.second,
          dayCursor.millisecond);
      if (out.length >= max) break;
      if (dayCursor.year > startLocal.year + 10) break;
    }
  } else if (freq == 'MONTHLY') {
    var k = 0;
    while (iterations++ < hardLimit && k < 600) {
      if (countLimit != null && generated >= countLimit) break;
      final totalMonths = startLocal.month - 1 + k * interval;
      final year = startLocal.year + totalMonths ~/ 12;
      final month = totalMonths % 12 + 1;
      final maxDay = DateTime.utc(year, month + 1, 0).day;
      final day = startLocal.day > maxDay ? maxDay : startLocal.day;
      final cur = DateTime.utc(year, month, day, startLocal.hour,
          startLocal.minute, startLocal.second, startLocal.millisecond);
      final startMs = epochOf(cur);
      if (untilMs != null && startMs > untilMs) break;
      if (startMs >= toMs) break;
      if (startMs >= event.startAtMs) addOccurrence(startMs);
      k++;
      if (out.length >= max) break;
    }
  } else if (freq == 'YEARLY') {
    var k = 0;
    while (iterations++ < hardLimit && k < 200) {
      if (countLimit != null && generated >= countLimit) break;
      final year = startLocal.year + k * interval;
      final maxDay = DateTime.utc(year, startLocal.month + 1, 0).day;
      final day = startLocal.day > maxDay ? maxDay : startLocal.day;
      final cur = DateTime.utc(
        year,
        startLocal.month,
        day,
        startLocal.hour,
        startLocal.minute,
        startLocal.second,
        startLocal.millisecond,
      );
      final startMs = epochOf(cur);
      if (untilMs != null && startMs > untilMs) break;
      if (startMs >= toMs) break;
      if (startMs >= event.startAtMs) addOccurrence(startMs);
      k++;
      if (out.length >= max) break;
    }
  } else {
    return (event.startAtMs < toMs && event.endAtMs > fromMs)
        ? [event]
        : const [];
  }
  return out;
}

/// Effective events across masters and single-occurrence exceptions.
List<MozeScheduleEvent> mozeEffectiveOccurrences(
  Iterable<MozeScheduleEvent> events, {
  required int fromMs,
  required int toMs,
  int max = 400,
}) {
  final list = events.toList(growable: false);
  final exceptionKeys = <String>{
    for (final e in list)
      if (e.recurrenceSourceId != null && e.originalOccurrenceStartMs != null)
        '${e.recurrenceSourceId}|${e.originalOccurrenceStartMs}',
  };
  final out = <MozeScheduleEvent>[];
  for (final e in list) {
    if (e.recurrenceSourceId != null) {
      if (e.active && e.startAtMs < toMs && e.endAtMs > fromMs) out.add(e);
      continue;
    }
    if (!e.isRecurring || e.source == 'device') {
      if (e.active && e.startAtMs < toMs && e.endAtMs > fromMs) out.add(e);
      continue;
    }
    for (final occ
        in mozeOccurrences(e, fromMs: fromMs, toMs: toMs, max: max)) {
      final baseStart = occ.startAtMs == e.startAtMs
          ? e.startAtMs
          : int.tryParse(occ.id.split('#occ#').last) ?? occ.startAtMs;
      if (exceptionKeys.contains('${e.id}|$baseStart')) continue;
      out.add(occ);
    }
    if (out.length >= max) break;
  }
  out.sort((a, b) => a.startAtMs.compareTo(b.startAtMs));
  return out.length > max ? out.sublist(0, max) : out;
}

/// Standard .ics offline import (no network); duplicates by UID+start are one identity.
List<MozeScheduleEvent> mozeParseIcs(String raw,
    {required String workspace, int tzOffsetMinutes = 540}) {
  final out = <MozeScheduleEvent>[];
  final unfolded = raw.replaceAll(RegExp(r'\r?\n[ \t]'), '');
  final blocks =
      RegExp(r'BEGIN:VEVENT([\s\S]*?)END:VEVENT').allMatches(unfolded);
  int? parseIcsDate(String v) {
    final m = RegExp(r'^(\d{4})(\d{2})(\d{2})(?:T(\d{2})(\d{2})(\d{2})?(Z)?)?')
        .firstMatch(v.trim());
    if (m == null) return null;
    final y = int.parse(m.group(1)!),
        mo = int.parse(m.group(2)!),
        d = int.parse(m.group(3)!);
    final hh = int.tryParse(m.group(4) ?? '') ?? 0;
    final mm = int.tryParse(m.group(5) ?? '') ?? 0;
    final utc = m.group(7) == 'Z';
    final ms = DateTime.utc(y, mo, d, hh, mm).millisecondsSinceEpoch;
    return utc ? ms : ms - tzOffsetMinutes * 60000;
  }

  for (final b in blocks) {
    final body = b.group(1)!;
    String? field(String name) {
      final m = RegExp('^' + RegExp.escape(name) + r'(?:;[^:]*)?:(.*)$',
              multiLine: true)
          .firstMatch(body);
      return m?.group(1)?.trim();
    }

    final uid = field('UID');
    final start = parseIcsDate(field('DTSTART') ?? '');
    if (start == null) continue;
    final end = parseIcsDate(field('DTEND') ?? '') ?? start + 3600000;
    final title = (field('SUMMARY') ?? 'Imported event')
        .replaceAll(r'\,', ',')
        .replaceAll(r'\;', ';');
    final loc = field('LOCATION');
    final rrule = field('RRULE');
    final id = 'ics_${uid ?? title}_${start}';
    out.add(MozeScheduleEvent(
      id: id,
      workspace: workspace,
      title: title,
      startAtMs: start,
      endAtMs: end,
      source: 'ics',
      uid: uid,
      rrule: rrule,
      location: loc,
      tzOffsetMinutes: tzOffsetMinutes,
    ));
  }
  // Deduplicate repeated import of the same event identity.
  final seen = <String>{};
  return [
    for (final e in out)
      if (seen.add(e.id)) e
  ];
}
