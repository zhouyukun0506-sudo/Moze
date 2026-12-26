// ---------------------------------------------------------------- #39 复习与错题
List<String> mozeParseStudySteps(String raw) => [
      for (final line in raw.split(RegExp(r'\r?\n')))
        if (line.trim().isNotEmpty)
          line.trim().replaceFirst(RegExp(r'^\d+[.、)）]\s*'), ''),
    ];

List<String> mozeSelectedPartSteps(
  List<String> steps, {
  required int startInclusive,
  required int endExclusive,
}) {
  if (steps.isEmpty) return const [];
  final start = startInclusive.clamp(0, steps.length);
  final end = endExclusive.clamp(start, steps.length);
  return steps.sublist(start, end);
}

enum MozeFsrsGrade { again, hard, good, easy }

class MozeStudyReviewItem {
  MozeStudyReviewItem({
    required this.id,
    required this.title,
    required this.steps,
    required this.errorCause,
    this.originalImagePath,
    this.selectedPartNote = '',
    this.currentStepIndex = 0,
    this.stage = 0,
    required this.nextReviewAtMs,
    required this.createdAtMs,
    this.reviewCount = 0,
    this.stabilityDays = 1.0,
    this.difficulty = 5.0,
    this.lastReviewedAtMs,
    this.sourcePage,
    this.cropRegionNote = '',
  });

  final String id;
  final String title;
  final List<String> steps;
  final String errorCause;
  final String? originalImagePath;
  final String selectedPartNote;
  final int currentStepIndex;
  final int stage;
  final int nextReviewAtMs;
  final int createdAtMs;
  final int reviewCount;
  final double stabilityDays;
  final double difficulty;
  final int? lastReviewedAtMs;
  final int? sourcePage;
  final String cropRegionNote;

  MozeStudyReviewItem copyWith({
    int? currentStepIndex,
    int? stage,
    int? nextReviewAtMs,
    int? reviewCount,
    double? stabilityDays,
    double? difficulty,
    int? lastReviewedAtMs,
    int? sourcePage,
    String? cropRegionNote,
  }) =>
      MozeStudyReviewItem(
        id: id,
        title: title,
        steps: List<String>.from(steps),
        errorCause: errorCause,
        originalImagePath: originalImagePath,
        selectedPartNote: selectedPartNote,
        currentStepIndex: currentStepIndex ?? this.currentStepIndex,
        stage: stage ?? this.stage,
        nextReviewAtMs: nextReviewAtMs ?? this.nextReviewAtMs,
        createdAtMs: createdAtMs,
        reviewCount: reviewCount ?? this.reviewCount,
        stabilityDays: stabilityDays ?? this.stabilityDays,
        difficulty: difficulty ?? this.difficulty,
        lastReviewedAtMs: lastReviewedAtMs ?? this.lastReviewedAtMs,
        sourcePage: sourcePage ?? this.sourcePage,
        cropRegionNote: cropRegionNote ?? this.cropRegionNote,
      );

  Map<String, Object?> toJson() => {
        'id': id,
        'title': title,
        'steps': List<String>.from(steps),
        'errorCause': errorCause,
        if (originalImagePath != null) 'originalImagePath': originalImagePath,
        'selectedPartNote': selectedPartNote,
        'currentStepIndex': currentStepIndex,
        'stage': stage,
        'nextReviewAtMs': nextReviewAtMs,
        'createdAtMs': createdAtMs,
        'reviewCount': reviewCount,
        'stabilityDays': stabilityDays,
        'difficulty': difficulty,
        if (lastReviewedAtMs != null) 'lastReviewedAtMs': lastReviewedAtMs,
        if (sourcePage != null) 'sourcePage': sourcePage,
        if (cropRegionNote.isNotEmpty) 'cropRegionNote': cropRegionNote,
      };

  static MozeStudyReviewItem? fromJson(Object? raw) {
    if (raw is! Map || raw['id'] == null || raw['title'] == null) return null;
    return MozeStudyReviewItem(
      id: '${raw['id']}',
      title: '${raw['title']}',
      steps: [for (final s in (raw['steps'] as List? ?? const [])) '$s'],
      errorCause: '${raw['errorCause'] ?? ''}',
      originalImagePath: raw['originalImagePath'] as String?,
      selectedPartNote: '${raw['selectedPartNote'] ?? ''}',
      currentStepIndex: (raw['currentStepIndex'] as num?)?.toInt() ?? 0,
      stage: (raw['stage'] as num?)?.toInt() ?? 0,
      nextReviewAtMs: (raw['nextReviewAtMs'] as num?)?.toInt() ?? 0,
      createdAtMs: (raw['createdAtMs'] as num?)?.toInt() ?? 0,
      reviewCount: (raw['reviewCount'] as num?)?.toInt() ?? 0,
      stabilityDays: (raw['stabilityDays'] as num?)?.toDouble() ?? 1.0,
      difficulty: (raw['difficulty'] as num?)?.toDouble() ?? 5.0,
      lastReviewedAtMs: (raw['lastReviewedAtMs'] as num?)?.toInt(),
      sourcePage: (raw['sourcePage'] as num?)?.toInt(),
      cropRegionNote: '${raw['cropRegionNote'] ?? ''}',
    );
  }
}

/// FSRS-inspired spaced repetition review update.
MozeStudyReviewItem mozeScheduleFsrsReview(
  MozeStudyReviewItem item, {
  required MozeFsrsGrade grade,
  required int nowMs,
}) {
  final curD = item.difficulty.clamp(1.0, 10.0);
  final curS = item.stabilityDays < 0.2 ? 0.5 : item.stabilityDays;
  final (nextD, nextS, nextStage, intervalMs) = switch (grade) {
    MozeFsrsGrade.again => (
        (curD + 1.2).clamp(1.0, 10.0),
        (curS * 0.45).clamp(0.25, 365.0),
        0,
        12 * 3600000,
      ),
    MozeFsrsGrade.hard => (
        (curD + 0.35).clamp(1.0, 10.0),
        (curS * 1.25).clamp(0.5, 365.0),
        item.stage.clamp(0, 5),
        ((curS * 1.25) * 86400000).round().clamp(12 * 3600000, 180 * 86400000),
      ),
    MozeFsrsGrade.good => (
        (curD - 0.15).clamp(1.0, 10.0),
        (curS * (1.85 - (curD - 5.0) * 0.08)).clamp(1.0, 365.0),
        (item.stage + 1).clamp(0, 5),
        ((curS * (1.85 - (curD - 5.0) * 0.08)) * 86400000)
            .round()
            .clamp(86400000, 365 * 86400000),
      ),
    MozeFsrsGrade.easy => (
        (curD - 0.6).clamp(1.0, 10.0),
        (curS * (2.6 - (curD - 5.0) * 0.1)).clamp(2.0, 365.0),
        (item.stage + 2).clamp(0, 5),
        ((curS * (2.6 - (curD - 5.0) * 0.1)) * 86400000)
            .round()
            .clamp(2 * 86400000, 365 * 86400000),
      ),
  };
  return item.copyWith(
    stage: nextStage,
    stabilityDays: nextS,
    difficulty: nextD,
    lastReviewedAtMs: nowMs,
    nextReviewAtMs: nowMs + intervalMs,
    reviewCount: item.reviewCount + 1,
  );
}

/// Spaced review compatibility helper mapping boolean correctness onto FSRS grades.
MozeStudyReviewItem mozeRecordReviewResult(
  MozeStudyReviewItem item, {
  required bool correct,
  required int nowMs,
}) =>
    mozeScheduleFsrsReview(
      item,
      grade: correct ? MozeFsrsGrade.good : MozeFsrsGrade.again,
      nowMs: nowMs,
    );

// ---------------------------------------------------------------- #40 旅行与生活决策
class MozeTripInput {
  const MozeTripInput({
    required this.people,
    required this.budgetUsd,
    required this.transportUnitUsd,
    required this.hotelPerNightUsd,
    required this.nights,
    required this.foodPerDayPerPersonUsd,
    required this.activityTotalUsd,
    required this.priceUpdatedAtMs,
  });

  final int people;
  final double budgetUsd;
  final double transportUnitUsd;
  final double hotelPerNightUsd;
  final int nights;
  final double foodPerDayPerPersonUsd;
  final double activityTotalUsd;
  final int priceUpdatedAtMs;

  MozeTripInput copyWith({
    int? people,
    double? budgetUsd,
    double? transportUnitUsd,
    int? nights,
  }) =>
      MozeTripInput(
        people: people ?? this.people,
        budgetUsd: budgetUsd ?? this.budgetUsd,
        transportUnitUsd: transportUnitUsd ?? this.transportUnitUsd,
        hotelPerNightUsd: hotelPerNightUsd,
        nights: nights ?? this.nights,
        foodPerDayPerPersonUsd: foodPerDayPerPersonUsd,
        activityTotalUsd: activityTotalUsd,
        priceUpdatedAtMs: priceUpdatedAtMs,
      );

  Map<String, Object?> toJson() => {
        'people': people,
        'budgetUsd': budgetUsd,
        'transportUnitUsd': transportUnitUsd,
        'hotelPerNightUsd': hotelPerNightUsd,
        'nights': nights,
        'foodPerDayPerPersonUsd': foodPerDayPerPersonUsd,
        'activityTotalUsd': activityTotalUsd,
        'priceUpdatedAtMs': priceUpdatedAtMs,
      };
}

class MozeTripAlternative {
  const MozeTripAlternative({
    required this.label,
    required this.totalUsd,
    required this.savingUsd,
    required this.adjustedInput,
  });
  final String label;
  final double totalUsd;
  final double savingUsd;
  final MozeTripInput adjustedInput;
}

class MozeTripResult {
  const MozeTripResult({
    required this.transportUsd,
    required this.hotelUsd,
    required this.foodUsd,
    required this.activityUsd,
    required this.totalUsd,
    required this.remainingUsd,
    required this.perPersonUsd,
    required this.infoAgeDays,
    required this.isStaleInfo,
    required this.warnings,
    required this.alternatives,
  });

  final double transportUsd;
  final double hotelUsd;
  final double foodUsd;
  final double activityUsd;
  final double totalUsd;
  final double remainingUsd;
  final double perPersonUsd;
  final double infoAgeDays;
  final bool isStaleInfo;
  final List<String> warnings;
  final List<MozeTripAlternative> alternatives;
}

double _tripTotalOf(MozeTripInput i) =>
    i.transportUnitUsd * i.people +
    i.hotelPerNightUsd * i.nights +
    i.foodPerDayPerPersonUsd * i.people * i.nights +
    i.activityTotalUsd;

MozeTripResult computeMozeTripPlan(MozeTripInput input, {int? nowMs}) {
  final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
  final transport = input.transportUnitUsd * input.people;
  final hotel = input.hotelPerNightUsd * input.nights;
  final food = input.foodPerDayPerPersonUsd * input.people * input.nights;
  final activity = input.activityTotalUsd;
  final total = transport + hotel + food + activity;
  final ageDays =
      ((now - input.priceUpdatedAtMs) / 86400000).clamp(0.0, 3650.0);
  final warnings = <String>[];
  if (total > input.budgetUsd) {
    warnings.add(
        '超出预算 ${(total - input.budgetUsd).toStringAsFixed(2)} 美元，请采用备选方案或调整参数');
  }
  if (input.people <= 0) warnings.add('人数必须大于 0');
  if (ageDays > 7) {
    warnings.add('价格数据已 ${ageDays.toStringAsFixed(1)} 天未更新，属于历史参考而非实时报价');
  }
  final altNightInput =
      input.copyWith(nights: input.nights > 1 ? input.nights - 1 : 1);
  final altNightTotal = _tripTotalOf(altNightInput);
  final altTransportInput =
      input.copyWith(transportUnitUsd: input.transportUnitUsd * 0.8);
  final altTransportTotal = _tripTotalOf(altTransportInput);
  final alternatives = <MozeTripAlternative>[
    if (input.nights > 1)
      MozeTripAlternative(
        label: '少住 1 晚（改为 ${input.nights - 1} 晚）',
        totalUsd: altNightTotal,
        savingUsd: total - altNightTotal,
        adjustedInput: altNightInput,
      ),
    MozeTripAlternative(
      label: '交通改经济档（单价 8 折估算）',
      totalUsd: altTransportTotal,
      savingUsd: total - altTransportTotal,
      adjustedInput: altTransportInput,
    ),
  ];
  return MozeTripResult(
    transportUsd: transport,
    hotelUsd: hotel,
    foodUsd: food,
    activityUsd: activity,
    totalUsd: total,
    remainingUsd: input.budgetUsd - total,
    perPersonUsd: input.people > 0 ? total / input.people : total,
    infoAgeDays: ageDays,
    isStaleInfo: ageDays > 7,
    warnings: warnings,
    alternatives: alternatives,
  );
}

// ---------------------------------------------------------------- #49/#50 单执行者协作
class MozeRolePlan {
  const MozeRolePlan({
    required this.roleId,
    required this.title,
    required this.mode, // '执行者（唯一可写）' | '只读资料' | '只读建议'
    required this.canWrite,
    required this.usesData,
  });
  final String roleId;
  final String title;
  final String mode;
  final bool canWrite;
  final List<String> usesData;
}

List<MozeRolePlan> mozePlanSingleWriterRoles({
  required String executorRoleId,
  required List<({String id, String title})> participants,
  required List<String> dataSources,
}) {
  return [
    for (final p in participants)
      if (p.id == executorRoleId)
        MozeRolePlan(
          roleId: p.id,
          title: p.title,
          mode: '执行者（唯一可写）',
          canWrite: true,
          usesData: dataSources,
        )
      else
        MozeRolePlan(
          roleId: p.id,
          title: p.title,
          mode: '只读建议（不写目标）',
          canWrite: false,
          usesData: dataSources,
        ),
  ];
}

class MozeExecutorLeaseRegistry {
  final Map<String, String> _objectHolder = {}; // objectId -> executorId
  final Map<String, String> _objectRun = {}; // objectId -> runId
  final Set<String> _stoppedRuns = {};

  bool isRunStopped(String runId) => _stoppedRuns.contains(runId);

  bool canDispatch(String runId) => !_stoppedRuns.contains(runId);

  String? acquireLease(String objectId, String executorId, String runId) {
    final holder = _objectHolder[objectId];
    if (holder != null && holder != executorId) {
      return '目标「$objectId」已由执行者 $holder 持有执行权，其余助理只能只读建议。';
    }
    _objectHolder[objectId] = executorId;
    _objectRun[objectId] = runId;
    _stoppedRuns.remove(runId);
    return null;
  }

  void releaseObject(String objectId) {
    _objectHolder.remove(objectId);
    _objectRun.remove(objectId);
  }

  void stopRun(String runId) {
    _stoppedRuns.add(runId);
    final objects = [
      for (final e in _objectRun.entries)
        if (e.value == runId) e.key,
    ];
    for (final o in objects) {
      _objectHolder.remove(o);
      _objectRun.remove(o);
    }
  }

  Map<String, Object?> toJson() => {
        'leases': {
          for (final e in _objectHolder.entries)
            e.key: {'executorId': e.value, 'runId': _objectRun[e.key] ?? ''},
        },
        'stoppedRuns': _stoppedRuns.toList(),
      };

  void loadJson(Map<String, Object?> raw) {
    _objectHolder.clear();
    _objectRun.clear();
    _stoppedRuns.clear();
    final leases = raw['leases'];
    if (leases is Map) {
      for (final e in leases.entries) {
        final v = e.value;
        if (v is Map) {
          _objectHolder['${e.key}'] = '${v['executorId']}';
          _objectRun['${e.key}'] = '${v['runId']}';
        }
      }
    }
    for (final r in (raw['stoppedRuns'] as List? ?? const [])) {
      _stoppedRuns.add('$r');
    }
  }
}

// ---------------------------------------------------------------- #54 工作流模板
String scrubMozeWorkflowParam(String raw) {
  var s = raw;
  s = s.replaceAll(RegExp(r'sk-[A-Za-z0-9]{8,}'), '[已去除密钥]');
  s = s.replaceAll(
      RegExp(r'(password|token|secret)\s*[:=]\s*\S+', caseSensitive: false),
      r'\1=[已去除]');
  s = s.replaceAll(RegExp(r'/Users/[^\s,)]+'), '[相对来源标签]');
  return s;
}

class MozeWorkflowTemplate {
  const MozeWorkflowTemplate({
    required this.id,
    required this.title,
    required this.filterTerms,
    required this.formatLine,
    required this.fileName,
    required this.createdAtMs,
  });

  final String id;
  final String title;
  final List<String> filterTerms;
  final String formatLine;
  final String fileName;
  final int createdAtMs;

  Map<String, Object?> toJson() => {
        'id': id,
        'title': title,
        'filterTerms': filterTerms,
        'formatLine': formatLine,
        'fileName': fileName,
        'createdAtMs': createdAtMs,
      };

  static MozeWorkflowTemplate? fromJson(Object? raw) {
    if (raw is! Map || raw['id'] == null) return null;
    return MozeWorkflowTemplate(
      id: '${raw['id']}',
      title: '${raw['title'] ?? ''}',
      filterTerms: [
        for (final e in (raw['filterTerms'] as List? ?? const [])) '$e'
      ],
      formatLine: '${raw['formatLine'] ?? ''}',
      fileName: '${raw['fileName'] ?? 'workflow-summary.md'}',
      createdAtMs: (raw['createdAtMs'] as num?)?.toInt() ?? 0,
    );
  }

  String safeFileName() {
    final base = fileName.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    return base.endsWith('.md') ? base : '$base.md';
  }
}

List<Map<String, Object?>> selectMozeWorkflowSources(
  MozeWorkflowTemplate template,
  List<Map<String, Object?>> items,
) {
  final terms = [
    for (final t in template.filterTerms)
      if (t.trim().isNotEmpty) t.toLowerCase()
  ];
  return [
    for (final item in items)
      if (terms.isEmpty ||
          terms.any((t) =>
              '${item['title'] ?? ''}'.toLowerCase().contains(t) ||
              '${item['content'] ?? ''}'.toLowerCase().contains(t)))
        item,
  ];
}

String renderMozeWorkflowMarkdown(
  MozeWorkflowTemplate template,
  List<Map<String, Object?>> selected, {
  required int nowMs,
}) {
  final lines = StringBuffer()
    ..writeln('# ${template.title}')
    ..writeln()
    ..writeln(
        '生成时间：${DateTime.fromMillisecondsSinceEpoch(nowMs).toIso8601String()}')
    ..writeln('来源数量：${selected.length}（来自已授权且未撤权的项目资料）')
    ..writeln();
  for (var i = 0; i < selected.length; i++) {
    final item = selected[i];
    final line = template.formatLine
        .replaceAll('{index}', '${i + 1}')
        .replaceAll('{title}', '${item['title'] ?? ''}')
        .replaceAll(
            '{source}', '${item['source'] ?? item['fileName'] ?? '项目资料'}')
        .replaceAll(
            '{content}', '${item['content'] ?? ''}'.replaceAll('\n', ' '));
    lines.writeln(line);
  }
  return lines.toString();
}
