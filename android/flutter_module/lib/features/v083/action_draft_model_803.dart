import '../v082/selection_todo_802.dart';

/// 803：统一行动草案。把 801/802 分散的“选段待办、方案预演、暂停续做”
/// 收拢到同一个 draftId 与同一份持久化状态，不另建任务库。

enum ActionDraftLifecycle {
  draft,
  previewed,
  confirmed,
  executing,
  partial,
  succeeded,
  reconciling,
  undone,
}

enum ActionDraftItemKind { todo, schedule, file }

enum ActionDraftItemStatus { pending, completed, failed, conflict, unverified, skipped, undone }

enum ActionPreviewGroup { execute, linked, skipped }

enum ActionResumeBlock {
  workspaceMismatch,
  revoked,
  sourceUnavailable,
  stale,
  finished,
}

const int kActionDraftStaleMs = 72 * 60 * 60 * 1000;

String _enumName(Object e) => e.toString().split('.').last;

T _enumByName<T extends Enum>(List<T> values, Object? raw, T fallback) {
  final s = '$raw';
  for (final v in values) {
    if (v.name == s || _enumName(v) == s) return v;
  }
  return fallback;
}

String actionDraftItemKindLabel(ActionDraftItemKind kind) => switch (kind) {
      ActionDraftItemKind.schedule => '日程',
      ActionDraftItemKind.file => '文件',
      ActionDraftItemKind.todo => '待办',
    };

ActionPreviewGroup actionDraftPreviewGroup(ActionDraftItem item) {
  if (!item.selected || item.status == ActionDraftItemStatus.skipped) {
    return ActionPreviewGroup.skipped;
  }
  return item.linked ? ActionPreviewGroup.linked : ActionPreviewGroup.execute;
}

class ActionDraftItem {
  const ActionDraftItem({
    required this.id,
    required this.kind,
    required this.title,
    this.linked = false,
    this.selected = true,
    this.dueAtMs,
    this.endAtMs,
    this.notes = '',
    this.filePath,
    this.fileContent,
    this.conflictReason,
    this.reversibleLocal = true,
    this.skippedByUser = false,
    this.status = ActionDraftItemStatus.pending,
    this.message = '',
    this.targetId,
    this.beforeSnapshot,
    this.receipt,
  });

  final String id;
  final ActionDraftItemKind kind;
  final String title;
  final bool linked;
  final bool selected;
  final int? dueAtMs;
  final int? endAtMs;
  final String notes;
  final String? filePath;
  final String? fileContent;
  final String? conflictReason;
  final bool reversibleLocal;
  final bool skippedByUser;
  final ActionDraftItemStatus status;
  final String message;
  final String? targetId;
  final Map<String, Object?>? beforeSnapshot;
  final Map<String, Object?>? receipt;

  String get targetContentKey =>
      '$targetId|${title.trim()}|${dueAtMs ?? 0}|${endAtMs ?? 0}|$notes|${kind.name}';

  bool get needsExecution =>
      selected &&
      conflictReason == null &&
      (status == ActionDraftItemStatus.pending ||
          status == ActionDraftItemStatus.failed ||
          status == ActionDraftItemStatus.conflict);

  bool get isDone =>
      status == ActionDraftItemStatus.completed ||
      status == ActionDraftItemStatus.undone;

  ActionDraftItem copyWith({
    String? title,
    bool? linked,
    bool? selected,
    int? dueAtMs,
    bool clearDueAtMs = false,
    int? endAtMs,
    bool clearEndAtMs = false,
    String? notes,
    String? filePath,
    String? fileContent,
    bool clearFilePath = false,
    bool clearFileContent = false,
    String? conflictReason,
    bool clearConflictReason = false,
    bool? reversibleLocal,
    bool? skippedByUser,
    ActionDraftItemStatus? status,
    String? message,
    String? targetId,
    Map<String, Object?>? beforeSnapshot,
    bool clearBeforeSnapshot = false,
    Map<String, Object?>? receipt,
    bool clearReceipt = false,
  }) {
    return ActionDraftItem(
      id: id,
      kind: kind,
      title: title ?? this.title,
      linked: linked ?? this.linked,
      selected: selected ?? this.selected,
      dueAtMs: clearDueAtMs ? null : (dueAtMs ?? this.dueAtMs),
      endAtMs: clearEndAtMs ? null : (endAtMs ?? this.endAtMs),
      notes: notes ?? this.notes,
      filePath: clearFilePath ? null : (filePath ?? this.filePath),
      fileContent: clearFileContent ? null : (fileContent ?? this.fileContent),
      conflictReason: clearConflictReason ? null : (conflictReason ?? this.conflictReason),
      reversibleLocal: reversibleLocal ?? this.reversibleLocal,
      skippedByUser: skippedByUser ?? this.skippedByUser,
      status: status ?? this.status,
      message: message ?? this.message,
      targetId: targetId ?? this.targetId,
      beforeSnapshot: clearBeforeSnapshot ? null : (beforeSnapshot ?? this.beforeSnapshot),
      receipt: clearReceipt ? null : (receipt ?? this.receipt),
    );
  }

  Map<String, Object?> toJson() => {
        'id': id,
        'kind': kind.name,
        'title': title,
        'linked': linked,
        'selected': selected,
        if (dueAtMs != null) 'dueAtMs': dueAtMs,
        if (endAtMs != null) 'endAtMs': endAtMs,
        'notes': notes,
        if (filePath != null) 'filePath': filePath,
        if (fileContent != null) 'fileContent': fileContent,
        if (conflictReason != null) 'conflictReason': conflictReason,
        'reversibleLocal': reversibleLocal,
        'skippedByUser': skippedByUser,
        'status': status.name,
        'message': message,
        if (targetId != null) 'targetId': targetId,
        if (beforeSnapshot != null) 'beforeSnapshot': beforeSnapshot,
        if (receipt != null) 'receipt': receipt,
      };

  static ActionDraftItem fromJson(Map<String, Object?> m) {
    Map<String, Object?>? readMap(Object? v) =>
        v is Map ? {for (final e in v.entries) '${e.key}': e.value} : null;
    return ActionDraftItem(
      id: '${m['id'] ?? ''}',
      kind: _enumByName(ActionDraftItemKind.values, m['kind'], ActionDraftItemKind.todo),
      title: '${m['title'] ?? ''}',
      linked: m['linked'] == true,
      selected: m['selected'] as bool? ?? true,
      dueAtMs: (m['dueAtMs'] as num?)?.toInt(),
      endAtMs: (m['endAtMs'] as num?)?.toInt(),
      notes: '${m['notes'] ?? ''}',
      filePath: m['filePath'] as String?,
      fileContent: m['fileContent'] as String?,
      conflictReason: m['conflictReason'] as String?,
      reversibleLocal: m['reversibleLocal'] as bool? ?? true,
      skippedByUser: m['skippedByUser'] == true,
      status: _enumByName(
          ActionDraftItemStatus.values, m['status'], ActionDraftItemStatus.pending),
      message: '${m['message'] ?? ''}',
      targetId: m['targetId'] as String?,
      beforeSnapshot: readMap(m['beforeSnapshot']),
      receipt: readMap(m['receipt']),
    );
  }
}

class ActionDraft {
  const ActionDraft({
    required this.draftId,
    required this.workspaceId,
    required this.title,
    required this.createdAtMs,
    required this.updatedAtMs,
    this.threadId,
    this.sourceMessageId,
    this.sourceRangeStart,
    this.sourceRangeEnd,
    this.sourceVersionDigest,
    this.exportDirectory,
    this.excerpt = '',
    this.privateSource = false,
    this.sourceRevoked = false,
    this.items = const [],
    this.confirmedItemIds = const [],
    this.state = ActionDraftLifecycle.draft,
    this.pausedAtMs,
    this.currentStepIndex = 0,
    this.remainingMinutes = 15,
    this.stepAnchor = '',
    this.stepOffset = 0,
    this.stepDigest = '',
    this.stepFormDraft = const {},
  });

  final String draftId;
  final String workspaceId;
  final String title;
  final int createdAtMs;
  final int updatedAtMs;
  final String? threadId;
  final String? sourceMessageId;
  final int? sourceRangeStart;
  final int? sourceRangeEnd;
  final String? sourceVersionDigest;
  final String? exportDirectory;
  final String excerpt;
  final bool privateSource;
  final bool sourceRevoked;
  final List<ActionDraftItem> items;

  /// 上次确认过的子项 ID 集合：重开预演默认勾选它，而不是无脑全选。
  final List<String> confirmedItemIds;
  final ActionDraftLifecycle state;
  final int? pausedAtMs;
  final int currentStepIndex;
  final int remainingMinutes;
  final String stepAnchor;
  final int stepOffset;
  final String stepDigest;
  final Map<String, String> stepFormDraft;

  int get stepCount => items.isEmpty ? 1 : items.length;

  String get safeSourceTag => '[moze-draft:$draftId]';

  List<ActionDraftItem> get groupExecute => [
        for (final e in items)
          if (actionDraftPreviewGroup(e) == ActionPreviewGroup.execute) e,
      ];

  List<ActionDraftItem> get groupLinked => [
        for (final e in items)
          if (actionDraftPreviewGroup(e) == ActionPreviewGroup.linked) e,
      ];

  List<ActionDraftItem> get groupSkipped => [
        for (final e in items)
          if (actionDraftPreviewGroup(e) == ActionPreviewGroup.skipped) e,
      ];

  List<ActionDraftItem> get conflicts => [
        for (final e in items)
          if (e.conflictReason != null && e.selected) e,
      ];

  List<ActionDraftItem> get selectedRunnable => [
        for (final e in items)
          if (e.selected && e.conflictReason == null) e,
      ];

  List<ActionDraftItem> get completedItems => [
        for (final e in items)
          if (e.status == ActionDraftItemStatus.completed) e,
      ];

  int get unverifiedCount => items
      .where((e) => e.status == ActionDraftItemStatus.unverified)
      .length;

  int get failedOrConflictCount => items
      .where((e) =>
          e.status == ActionDraftItemStatus.failed ||
          e.status == ActionDraftItemStatus.conflict)
      .length;

  int get skippedCount => items
      .where((e) =>
          e.status == ActionDraftItemStatus.skipped ||
          (e.skippedByUser && e.status != ActionDraftItemStatus.completed))
      .length;

  bool get hasReversibleCompleted =>
      items.any((e) => e.status == ActionDraftItemStatus.completed && e.reversibleLocal);

  ActionDraft copyWith({
    String? title,
    int? updatedAtMs,
    String? excerpt,
    bool? privateSource,
    bool? sourceRevoked,
    List<ActionDraftItem>? items,
    List<String>? confirmedItemIds,
    ActionDraftLifecycle? state,
    int? pausedAtMs,
    bool clearPausedAtMs = false,
    int? currentStepIndex,
    int? remainingMinutes,
    String? stepAnchor,
    int? stepOffset,
    String? stepDigest,
    Map<String, String>? stepFormDraft,
    String? exportDirectory,
  }) {
    final nextPrivate = privateSource ?? this.privateSource;
    final nextRevoked = sourceRevoked ?? this.sourceRevoked;
    return ActionDraft(
      draftId: draftId,
      workspaceId: workspaceId,
      title: title ?? this.title,
      createdAtMs: createdAtMs,
      updatedAtMs: updatedAtMs ?? this.updatedAtMs,
      threadId: threadId,
      sourceMessageId: sourceMessageId,
      sourceRangeStart: sourceRangeStart,
      sourceRangeEnd: sourceRangeEnd,
      sourceVersionDigest: sourceVersionDigest,
      excerpt: nextRevoked ? '' : (excerpt ?? this.excerpt),
      privateSource: nextPrivate,
      sourceRevoked: nextRevoked,
      items: items ?? this.items,
      confirmedItemIds: confirmedItemIds ?? this.confirmedItemIds,
      state: state ?? this.state,
      pausedAtMs: clearPausedAtMs ? null : (pausedAtMs ?? this.pausedAtMs),
      currentStepIndex: currentStepIndex ?? this.currentStepIndex,
      remainingMinutes: remainingMinutes ?? this.remainingMinutes,
      stepAnchor: stepAnchor ?? this.stepAnchor,
      stepOffset: stepOffset ?? this.stepOffset,
      stepDigest: stepDigest ?? this.stepDigest,
      stepFormDraft: stepFormDraft ?? this.stepFormDraft,
      exportDirectory: exportDirectory ?? this.exportDirectory,
    );
  }

  Map<String, Object?> toJson({bool forDisk = true}) {
    final stripExcerpt = forDisk && (privateSource || sourceRevoked);
    return {
      'draftId': draftId,
      'workspaceId': workspaceId,
      'title': title,
      'createdAtMs': createdAtMs,
      'updatedAtMs': updatedAtMs,
      if (threadId != null) 'threadId': threadId,
      if (sourceMessageId != null) 'sourceMessageId': sourceMessageId,
      if (sourceRangeStart != null) 'sourceRangeStart': sourceRangeStart,
      if (sourceRangeEnd != null) 'sourceRangeEnd': sourceRangeEnd,
      if (sourceVersionDigest != null) 'sourceVersionDigest': sourceVersionDigest,
      if (exportDirectory != null) 'exportDirectory': exportDirectory,
      'excerpt': stripExcerpt ? '' : excerpt,
      'privateSource': privateSource,
      'sourceRevoked': sourceRevoked,
      'items': [for (final e in items) e.toJson()],
      'confirmedItemIds': confirmedItemIds,
      'state': state.name,
      if (pausedAtMs != null) 'pausedAtMs': pausedAtMs,
      'currentStepIndex': currentStepIndex,
      'remainingMinutes': remainingMinutes,
      'stepAnchor': stepAnchor,
      'stepOffset': stepOffset,
      'stepDigest': stepDigest,
      'stepFormDraft': stepFormDraft,
    };
  }

  static ActionDraft fromJson(Map<String, Object?> m) {
    final rawItems = m['items'];
    final rawIds = m['confirmedItemIds'];
    final rawForm = m['stepFormDraft'];
    final revoked = m['sourceRevoked'] == true;
    return ActionDraft(
      draftId: '${m['draftId'] ?? ''}',
      workspaceId: '${m['workspaceId'] ?? ''}',
      title: '${m['title'] ?? ''}',
      createdAtMs: (m['createdAtMs'] as num?)?.toInt() ?? 0,
      updatedAtMs: (m['updatedAtMs'] as num?)?.toInt() ?? 0,
      threadId: m['threadId'] as String?,
      sourceMessageId: m['sourceMessageId'] as String?,
      sourceRangeStart: (m['sourceRangeStart'] as num?)?.toInt(),
      sourceRangeEnd: (m['sourceRangeEnd'] as num?)?.toInt(),
      sourceVersionDigest: m['sourceVersionDigest'] as String?,
      exportDirectory: m['exportDirectory'] as String?,
      excerpt: revoked ? '' : '${m['excerpt'] ?? ''}',
      privateSource: m['privateSource'] == true,
      sourceRevoked: revoked,
      items: [
        if (rawItems is List)
          for (final r in rawItems)
            if (r is Map)
              ActionDraftItem.fromJson({for (final e in r.entries) '${e.key}': e.value}),
      ],
      confirmedItemIds: [
        if (rawIds is List) for (final e in rawIds) '$e',
      ],
      state: _enumByName(
          ActionDraftLifecycle.values, m['state'], ActionDraftLifecycle.draft),
      pausedAtMs: (m['pausedAtMs'] as num?)?.toInt(),
      currentStepIndex: (m['currentStepIndex'] as num?)?.toInt() ?? 0,
      remainingMinutes: (m['remainingMinutes'] as num?)?.toInt() ?? 15,
      stepAnchor: '${m['stepAnchor'] ?? ''}',
      stepOffset: (m['stepOffset'] as num?)?.toInt() ?? 0,
      stepDigest: '${m['stepDigest'] ?? ''}',
      stepFormDraft: rawForm is Map
          ? {for (final e in rawForm.entries) '${e.key}': '${e.value}'}
          : const {},
    );
  }
}

/// 统一续做守卫：Now 岛、聊天回执条、步骤页三处必须调用同一函数。
/// 返回 null 表示允许“一键继续”；否则只给“查看当时进度 / 放弃”。
ActionResumeBlock? mozeActionDraftResumeBlock(
  ActionDraft draft, {
  required String currentWorkspaceId,
  required int nowMs,
  bool sourceAvailable = true,
}) {
  if (draft.workspaceId != currentWorkspaceId) {
    return ActionResumeBlock.workspaceMismatch;
  }
  if (draft.sourceRevoked) return ActionResumeBlock.revoked;
  if (!sourceAvailable && !draft.privateSource && draft.sourceMessageId != null) {
    return ActionResumeBlock.sourceUnavailable;
  }
  final activeRemaining = draft.items.where((e) {
    if (e.status == ActionDraftItemStatus.skipped || e.skippedByUser) return false;
    return e.status == ActionDraftItemStatus.pending ||
        e.status == ActionDraftItemStatus.failed ||
        e.status == ActionDraftItemStatus.conflict ||
        e.status == ActionDraftItemStatus.unverified;
  }).length;
  if (draft.state == ActionDraftLifecycle.undone ||
      draft.state == ActionDraftLifecycle.succeeded ||
      activeRemaining == 0 && draft.items.isNotEmpty) {
    return ActionResumeBlock.finished;
  }
  final anchorMs = draft.pausedAtMs ?? draft.updatedAtMs;
  if (anchorMs > 0 && nowMs - anchorMs > kActionDraftStaleMs) {
    return ActionResumeBlock.stale;
  }
  return null;
}

bool mozeCanResumeActionDraft(
  ActionDraft draft, {
  required String currentWorkspaceId,
  required int nowMs,
  bool sourceAvailable = true,
}) =>
    mozeActionDraftResumeBlock(
          draft,
          currentWorkspaceId: currentWorkspaceId,
          nowMs: nowMs,
          sourceAvailable: sourceAvailable,
        ) ==
        null;

String actionDraftResumeBlockLabel(ActionResumeBlock block) => switch (block) {
      ActionResumeBlock.workspaceMismatch => '该进度属于其他工作区，请到原工作区继续',
      ActionResumeBlock.revoked => '来源权限已撤回或草案已作废，不再支持一键继续',
      ActionResumeBlock.sourceUnavailable => '来源消息已删除或当前不可读，请核对进度后手动处理',
      ActionResumeBlock.stale => '暂停已超过 72 小时，请核对当时进度后手动继续',
      ActionResumeBlock.finished => '该草案已处理完毕',
    };

/// 从选段构建统一行动草案（纯函数，默认全选非冲突项；含明确时刻时附带可单独取消的联动日程项）。
ActionDraft mozeBuildActionDraftFromSelection({
  required String excerpt,
  required String workspaceScope,
  required int nowMs,
  required int tzOffsetMinutes,
  String? draftId,
  String? threadId,
  String? messageId,
  int? rangeStart,
  int? rangeEnd,
  bool privateSource = false,
  List<String>? extraExcerpts,
}) {
  final clean = excerpt.trim();
  final todoDraft = mozeBuildSelectionTodoDraft(
    excerpt: clean,
    workspaceScope: workspaceScope,
    nowMs: nowMs,
    tzOffsetMinutes: tzOffsetMinutes,
    threadId: threadId,
    messageId: messageId,
    rangeStart: rangeStart,
    rangeEnd: rangeEnd,
  );
  final id = draftId ??
      'ad_${nowMs}_${(todoDraft.sourceKey.hashCode.abs() % 0xffffff).toRadixString(16)}';
  final clauses = <String>[
    for (final raw in clean.split(RegExp(r'[\n；;]+')))
      if (raw.trim().isNotEmpty) raw.trim(),
  ];
  if (extraExcerpts != null) {
    for (final e in extraExcerpts) {
      final c = e.trim();
      if (c.isNotEmpty && !clauses.contains(c)) clauses.add(c);
    }
  }
  final effectiveClauses = clauses.isEmpty ? <String>[clean] : clauses.take(4).toList();
  final firstTitle = todoDraft.actionDraft.title.trim().isNotEmpty
      ? todoDraft.actionDraft.title.trim()
      : clean;
  final items = <ActionDraftItem>[];
  for (var i = 0; i < effectiveClauses.length; i++) {
    items.add(ActionDraftItem(
      id: 'it_${i + 1}',
      kind: ActionDraftItemKind.todo,
      title: i == 0 ? firstTitle : effectiveClauses[i],
      dueAtMs: i == 0 && todoDraft.hasExplicitClock ? todoDraft.actionDraft.startAtMs : null,
      notes: '',
    ));
  }
  final clockMs = todoDraft.actionDraft.startAtMs;
  if (todoDraft.hasExplicitClock && clockMs != null) {
    items.add(ActionDraftItem(
      id: 'it_linked_clock',
      kind: ActionDraftItemKind.schedule,
      title: effectiveClauses.first,
      linked: true,
      dueAtMs: clockMs,
      endAtMs: clockMs + const Duration(minutes: 30).inMilliseconds,
      notes: '由选段时间自动带出的日程草案',
    ));
  }
  return ActionDraft(
    draftId: id,
    workspaceId: workspaceScope,
    title: effectiveClauses.length == 1 ? firstTitle : '$firstTitle 等 ${effectiveClauses.length} 项',
    createdAtMs: nowMs,
    updatedAtMs: nowMs,
    threadId: threadId,
    sourceMessageId: messageId,
    sourceRangeStart: rangeStart,
    sourceRangeEnd: rangeEnd,
    sourceVersionDigest: carryFingerprintOf(excerpt),
    excerpt: privateSource ? '' : clean,
    privateSource: privateSource,
    items: items,
    state: ActionDraftLifecycle.draft,
    remainingMinutes: todoDraft.actionDraft.startAtMs != null ? 20 : 15,
  );
}

String carryFingerprintOf(String text) {
  var hash = 0x811c9dc5;
  for (final codeUnit in text.codeUnits) {
    hash ^= codeUnit;
    hash = (hash * 0x01000193) & 0xffffffff;
  }
  return hash.toRadixString(16).padLeft(8, '0');
}
