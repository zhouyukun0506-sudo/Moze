class MozeTaskCostSummary {
  const MozeTaskCostSummary({
    required this.taskId,
    required this.modelCalls,
    required this.toolCalls,
    required this.toolDurationMs,
    required this.retries,
    required this.cachedTokens,
    required this.knownBillUsd,
    required this.estimatedCostUsd,
    required this.unknownCostCount,
  });

  final String taskId;
  final int modelCalls;
  final int toolCalls;
  final int toolDurationMs;
  final int retries;
  final int cachedTokens;
  final double knownBillUsd;
  final double estimatedCostUsd;
  final int unknownCostCount;

  double get knownPlusEstimatedUsd => knownBillUsd + estimatedCostUsd;

  Map<String, Object?> toJson() => {
        'taskId': taskId,
        'modelCalls': modelCalls,
        'toolCalls': toolCalls,
        'toolDurationMs': toolDurationMs,
        'retries': retries,
        'cachedTokens': cachedTokens,
        'knownBillUsd': knownBillUsd,
        'estimatedCostUsd': estimatedCostUsd,
        'unknownCostCount': unknownCostCount,
      };
}

/// Aggregates trace rows by taskId/runId/threadId.
/// Row shape: {taskId, kind: model|tool|retry, durationMs, cachedTokens,
/// costUsd?, estimatedCostUsd?, costBasis?: bill|estimate, toolName?}.
Map<String, MozeTaskCostSummary> summarizeMozeTaskCosts(
  Iterable<Map<String, Object?>> traces,
) {
  final buckets = <String, List<Map<String, Object?>>>{};
  for (final t in traces) {
    final id = '${t['taskId'] ?? t['runId'] ?? t['threadId'] ?? 'unassigned'}';
    buckets.putIfAbsent(id, () => []).add(t);
  }
  final out = <String, MozeTaskCostSummary>{};
  for (final e in buckets.entries) {
    var modelCalls = 0, toolCalls = 0, toolMs = 0, retries = 0, cached = 0, unknown = 0;
    var known = 0.0, estimated = 0.0;
    for (final row in e.value) {
      final kind = '${row['kind'] ?? 'model'}';
      if (kind == 'tool') {
        toolCalls++;
        toolMs += (row['durationMs'] as num?)?.toInt() ?? (row['toolMs'] as num?)?.toInt() ?? 0;
        continue;
      }
      if (kind == 'retry') {
        retries++;
        continue;
      }
      modelCalls++;
      cached += (row['cachedTokens'] as num?)?.toInt() ?? 0;
      if (row['isRetry'] == true) retries++;
      final cost = (row['costUsd'] as num?)?.toDouble();
      final est = (row['estimatedCostUsd'] as num?)?.toDouble();
      final basis = '${row['costBasis'] ?? ''}';
      if (basis == 'bill' || (cost != null && est == null)) {
        known += cost ?? 0;
      } else if (basis == 'estimate' || est != null) {
        estimated += est ?? cost ?? 0;
      } else {
        unknown++;
      }
    }
    out[e.key] = MozeTaskCostSummary(
      taskId: e.key,
      modelCalls: modelCalls,
      toolCalls: toolCalls,
      toolDurationMs: toolMs,
      retries: retries,
      cachedTokens: cached,
      knownBillUsd: known,
      estimatedCostUsd: estimated,
      unknownCostCount: unknown,
    );
  }
  return out;
}

class MozeModelBudgetPolicy {
  const MozeModelBudgetPolicy({
    this.perTaskUsd = 2.0,
    this.dailyUsd = 10.0,
    this.allowPaidOrExternalRetrySwitch = false,
  });

  final double perTaskUsd;
  final double dailyUsd;
  final bool allowPaidOrExternalRetrySwitch;
}

class MozeBudgetDecision {
  const MozeBudgetDecision({
    required this.canRun,
    required this.action,
    required this.reason,
  });

  final bool canRun;

  /// 'run' or 'deliver_existing_and_pause'.
  final String action;
  final String reason;
}

MozeBudgetDecision evaluateMozeBudgetGate({
  required MozeTaskCostSummary task,
  required double todayKnownPlusEstimatedUsd,
  required double nextCallEstimatedUsd,
  required MozeModelBudgetPolicy policy,
}) {
  if (task.knownPlusEstimatedUsd + nextCallEstimatedUsd > policy.perTaskUsd) {
    return MozeBudgetDecision(
      canRun: false,
      action: 'deliver_existing_and_pause',
      reason: '单次任务预算将达到 ${policy.perTaskUsd} 美元：先交付已有结果并暂停，未切换任何模型。',
    );
  }
  if (todayKnownPlusEstimatedUsd + nextCallEstimatedUsd > policy.dailyUsd) {
    return MozeBudgetDecision(
      canRun: false,
      action: 'deliver_existing_and_pause',
      reason: '每日预算将达到 ${policy.dailyUsd} 美元：先交付已有结果并暂停，明天或调整预算后再继续。',
    );
  }
  return const MozeBudgetDecision(canRun: true, action: 'run', reason: '预算内可继续');
}

class MozeModelRetryDecision {
  const MozeModelRetryDecision({
    required this.useFallback,
    required this.modelToUse,
    required this.status,
    required this.reason,
  });

  final bool useFallback;
  final String modelToUse;

  /// 'retry' or 'save_draft_and_pause'.
  final String status;
  final String reason;
}

MozeModelRetryDecision mozeRetryModelDecision({
  required String originalModel,
  required String? candidateFallbackModel,
  required bool fallbackIsPaidOrExternal,
  required MozeModelBudgetPolicy policy,
}) {
  final fallback = (candidateFallbackModel ?? '').trim();
  if (fallback.isEmpty || fallback == originalModel) {
    return MozeModelRetryDecision(
      useFallback: false,
      modelToUse: originalModel,
      status: 'retry',
      reason: '沿用原模型 $originalModel 重试，不切换接收方',
    );
  }
  if (!policy.allowPaidOrExternalRetrySwitch || fallbackIsPaidOrExternal) {
    return MozeModelRetryDecision(
      useFallback: false,
      modelToUse: originalModel,
      status: 'save_draft_and_pause',
      reason: '模型不可用；未经允许不切换到其他付费或外部模型（$fallback），已保留草稿并暂停，由用户决定',
    );
  }
  return MozeModelRetryDecision(
    useFallback: true,
    modelToUse: fallback,
    status: 'retry',
    reason: '用户已允许本轮备用模型切换：$originalModel → $fallback',
  );
}
