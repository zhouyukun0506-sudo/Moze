/// Local, privacy-preserving record of the last "open" attempt.
///
/// Only enum codes and timestamps live here. There is deliberately no API to
/// store message text, titles, paths, notification payloads, device ids,
/// grant tokens or keys: callers pass typed enums only, and the report is
/// rendered from fixed bilingual vocabulary.
library;

enum MozeOpenStage {
  notification,
  workspace,
  authorization,
  history,
  fileVerify
}

enum MozeOpenStageOutcome { notStarted, inProgress, completed, skipped, failed }

enum MozeOpenIssue {
  none,
  notificationMissingTarget,
  notificationUnsupportedPayload,
  notificationTargetGone,
  notificationDuplicate,
  workspaceOffline,
  workspaceCancelled,
  workspaceNotReady,
  workspaceTimeout,
  workspaceUnavailable,
  authorizationExpired,
  authorizationRevoked,
  authorizationUnverified,
  authorizationDenied,
  historyRunMissing,
  historyDeleted,
  historyOffline,
  historyConflict,
  historyIdentityMismatch,
  fileMappingMissing,
  fileNotFound,
  filePermission,
  fileOffline,
  fileExpired,
  fileMismatch,
  fileUnsupported,
  fileVerifyTimeout,
  unknown,
}

enum MozeOpenEntry {
  attention,
  workspaceSwitch,
  devices,
  handoffHistory,
}

enum MozeOpenSource {
  notification,
  attention,
  deepLink,
  workspaceSwitch,
  history,
  fileAction,
}

extension MozeOpenStageX on MozeOpenStage {
  MozeOpenEntry get entry => switch (this) {
        MozeOpenStage.notification => MozeOpenEntry.attention,
        MozeOpenStage.workspace => MozeOpenEntry.workspaceSwitch,
        MozeOpenStage.authorization => MozeOpenEntry.devices,
        MozeOpenStage.history => MozeOpenEntry.attention,
        MozeOpenStage.fileVerify => MozeOpenEntry.handoffHistory,
      };
}

extension MozeOpenIssueX on MozeOpenIssue {
  MozeOpenStage? get stage => switch (this) {
        MozeOpenIssue.none => null,
        MozeOpenIssue.notificationMissingTarget ||
        MozeOpenIssue.notificationUnsupportedPayload ||
        MozeOpenIssue.notificationTargetGone ||
        MozeOpenIssue.notificationDuplicate =>
          MozeOpenStage.notification,
        MozeOpenIssue.workspaceOffline ||
        MozeOpenIssue.workspaceCancelled ||
        MozeOpenIssue.workspaceNotReady ||
        MozeOpenIssue.workspaceTimeout ||
        MozeOpenIssue.workspaceUnavailable =>
          MozeOpenStage.workspace,
        MozeOpenIssue.authorizationExpired ||
        MozeOpenIssue.authorizationRevoked ||
        MozeOpenIssue.authorizationUnverified ||
        MozeOpenIssue.authorizationDenied =>
          MozeOpenStage.authorization,
        MozeOpenIssue.historyRunMissing ||
        MozeOpenIssue.historyDeleted ||
        MozeOpenIssue.historyOffline ||
        MozeOpenIssue.historyConflict ||
        MozeOpenIssue.historyIdentityMismatch =>
          MozeOpenStage.history,
        MozeOpenIssue.fileMappingMissing ||
        MozeOpenIssue.fileNotFound ||
        MozeOpenIssue.filePermission ||
        MozeOpenIssue.fileOffline ||
        MozeOpenIssue.fileExpired ||
        MozeOpenIssue.fileMismatch ||
        MozeOpenIssue.fileUnsupported ||
        MozeOpenIssue.fileVerifyTimeout =>
          MozeOpenStage.fileVerify,
        MozeOpenIssue.unknown => null,
      };
}

/// One stage of one open attempt. Contains no user data.
class MozeOpenStageRecord {
  const MozeOpenStageRecord({
    this.outcome = MozeOpenStageOutcome.notStarted,
    this.issue = MozeOpenIssue.none,
    this.updatedAt,
  });

  final MozeOpenStageOutcome outcome;
  final MozeOpenIssue issue;
  final DateTime? updatedAt;
}

/// Immutable report produced from the trace. Safe to render or copy verbatim.
class MozeOpenFailureReport {
  const MozeOpenFailureReport({
    required this.attempt,
    required this.source,
    required this.startedAt,
    required this.stages,
  });

  final int attempt;
  final MozeOpenSource source;
  final DateTime startedAt;
  final Map<MozeOpenStage, MozeOpenStageRecord> stages;

  MozeOpenStageRecord record(MozeOpenStage stage) =>
      stages[stage] ?? const MozeOpenStageRecord();

  /// First stage that failed, or was left in progress / never reached while an
  /// earlier stage already completed. Returns null when everything completed.
  MozeOpenEntry? get entry => primaryIncomplete?.entry;

  /// The stage whose outcome is worth explaining to the user.
  MozeOpenStage? get primaryIncomplete {
    final failed = MozeOpenStage.values
        .where((stage) => record(stage).outcome == MozeOpenStageOutcome.failed)
        .toList(growable: false);
    if (failed.isNotEmpty) return failed.first;
    for (final stage in MozeOpenStage.values) {
      final outcome = record(stage).outcome;
      if (outcome == MozeOpenStageOutcome.inProgress ||
          outcome == MozeOpenStageOutcome.notStarted) {
        final reachedEarlier = MozeOpenStage.values
            .takeWhile((item) => item != stage)
            .any((item) =>
                record(item).outcome == MozeOpenStageOutcome.completed ||
                record(item).outcome == MozeOpenStageOutcome.inProgress);
        if (outcome == MozeOpenStageOutcome.inProgress || reachedEarlier) {
          return stage;
        }
      }
    }
    return null;
  }

  bool get hasIncomplete => primaryIncomplete != null;

  /// Minimal machine-readable snapshot: enum names and timestamps only.
  Map<String, Object?> toRedactedMap() => <String, Object?>{
        'attempt': attempt,
        'source': source.name,
        'startedAt': startedAt.toUtc().millisecondsSinceEpoch,
        for (final stage in MozeOpenStage.values)
          stage.name: <String, Object?>{
            'outcome': record(stage).outcome.name,
            'issue': record(stage).issue.name,
          },
      };
}

/// Process-local trace of the most recent open flow.
///
/// Nothing is written to disk. A new attempt replaces the previous one so the
/// report never mixes two unrelated flows.
class MozeOpenTrace {
  MozeOpenTrace({DateTime Function()? clock}) : _clock = clock ?? DateTime.now;

  static final MozeOpenTrace instance = MozeOpenTrace();

  final DateTime Function() _clock;
  int _attempt = 0;
  MozeOpenSource? _source;
  DateTime? _startedAt;
  final Map<MozeOpenStage, MozeOpenStageRecord> _stages = {};

  void begin(MozeOpenSource source) {
    _attempt++;
    _source = source;
    _startedAt = _clock();
    _stages.clear();
    for (final stage in MozeOpenStage.values) {
      _stages[stage] = const MozeOpenStageRecord();
    }
  }

  void mark(
    MozeOpenStage stage,
    MozeOpenStageOutcome outcome, {
    MozeOpenIssue issue = MozeOpenIssue.none,
  }) {
    if (_source == null) begin(MozeOpenSource.notification);
    final issueStage = issue.stage;
    final safeIssue = outcome == MozeOpenStageOutcome.failed
        ? (issueStage == null || issueStage == stage
            ? issue
            : MozeOpenIssue.unknown)
        : MozeOpenIssue.none;
    _stages[stage] = MozeOpenStageRecord(
      outcome: outcome,
      issue: safeIssue,
      updatedAt: _clock(),
    );
  }

  void complete(MozeOpenStage stage) =>
      mark(stage, MozeOpenStageOutcome.completed);

  void fail(MozeOpenStage stage, MozeOpenIssue issue) =>
      mark(stage, MozeOpenStageOutcome.failed, issue: issue);

  void skip(MozeOpenStage stage) => mark(stage, MozeOpenStageOutcome.skipped);

  /// Marks stages that were never entered as not needed, keeping failures and
  /// completed stages as recorded. Call when an open attempt has settled.
  void finish() {
    for (final stage in MozeOpenStage.values) {
      if (_stage(stage).outcome == MozeOpenStageOutcome.notStarted) {
        skip(stage);
      }
    }
  }

  void reset() {
    _source = null;
    _startedAt = null;
    _stages.clear();
  }

  /// Returns null until at least one stage of an attempt was recorded.
  MozeOpenFailureReport? get report {
    final source = _source;
    final startedAt = _startedAt;
    if (source == null || startedAt == null) return null;
    final recorded = _stages.values
        .any((record) => record.outcome != MozeOpenStageOutcome.notStarted);
    if (!recorded) return null;
    return MozeOpenFailureReport(
      attempt: _attempt,
      source: source,
      startedAt: startedAt,
      stages: Map<MozeOpenStage, MozeOpenStageRecord>.unmodifiable({
        for (final stage in MozeOpenStage.values) stage: _stage(stage),
      }),
    );
  }

  MozeOpenStageRecord _stage(MozeOpenStage stage) =>
      _stages[stage] ?? const MozeOpenStageRecord();
}

/// Bilingual presentation for [MozeOpenFailureReport]. All labels are fixed
/// vocabulary so no payload text can leak into the diagnostics screen.
class MozeOpenFailureCopy {
  const MozeOpenFailureCopy(this.report);

  final MozeOpenFailureReport report;

  static String stageLabel(
      String Function(String en, String zh) t, MozeOpenStage stage) {
    return switch (stage) {
      MozeOpenStage.notification => t('Notification', '通知'),
      MozeOpenStage.workspace => t('Workspace', '工作区'),
      MozeOpenStage.authorization => t('Access', '授权'),
      MozeOpenStage.history => t('History target', '历史定位'),
      MozeOpenStage.fileVerify => t('File verification', '文件核对'),
    };
  }

  static String outcomeLabel(String Function(String en, String zh) t,
      MozeOpenStageOutcome outcome, MozeOpenIssue issue) {
    return switch (outcome) {
      MozeOpenStageOutcome.notStarted => t('Not reached', '未到达'),
      MozeOpenStageOutcome.inProgress => t('Not finished', '尚未完成'),
      MozeOpenStageOutcome.completed => t('Completed', '已完成'),
      MozeOpenStageOutcome.skipped => t('Not needed', '无需进行'),
      MozeOpenStageOutcome.failed =>
        '${t('Not finished', '未完成')} · ${issueLabel(t, issue)}',
    };
  }

  static String issueLabel(
      String Function(String en, String zh) t, MozeOpenIssue issue) {
    return switch (issue) {
      MozeOpenIssue.none => t('No detail', '无具体原因'),
      MozeOpenIssue.notificationMissingTarget => t(
          'this notification did not record a run or conversation target',
          '这条通知没有记录具体运行或会话'),
      MozeOpenIssue.notificationUnsupportedPayload => t(
          'the notification format is not supported by this version',
          '该通知格式不受当前版本支持'),
      MozeOpenIssue.notificationTargetGone =>
        t('the task it pointed to is no longer available', '通知指向的任务已不存在'),
      MozeOpenIssue.notificationDuplicate => t(
          'the same notification tap arrived twice and was deduplicated',
          '同一次通知点击重复到达，已去重'),
      MozeOpenIssue.workspaceOffline => t(
          'the target device is offline, so that workspace is not ready',
          '目标设备离线，工作区尚未就绪'),
      MozeOpenIssue.workspaceCancelled => t(
          'the switch was cancelled and the current workspace was kept',
          '已取消切换，保留当前工作区'),
      MozeOpenIssue.workspaceNotReady =>
        t('the workspace has not finished opening yet', '工作区尚未准备完成'),
      MozeOpenIssue.workspaceTimeout =>
        t('timed out waiting for the target workspace', '等待目标工作区超时'),
      MozeOpenIssue.workspaceUnavailable =>
        t('the target workspace could not be opened', '目标工作区无法打开'),
      MozeOpenIssue.authorizationExpired =>
        t('access expired; verify or pair again', '授权已过期，需要重新验证或配对'),
      MozeOpenIssue.authorizationRevoked =>
        t('access was revoked on the other device', '授权已在另一端被撤销'),
      MozeOpenIssue.authorizationUnverified =>
        t('access has not been confirmed yet', '授权尚未回读确认'),
      MozeOpenIssue.authorizationDenied =>
        t('this device has no permission for that action', '此设备没有该操作的权限'),
      MozeOpenIssue.historyRunMissing =>
        t('the matching run record was not found', '未找到对应的运行记录'),
      MozeOpenIssue.historyDeleted =>
        t('the matching task or run record was deleted', '对应任务或运行记录已删除'),
      MozeOpenIssue.historyOffline => t(
          'history is temporarily unreadable while the source is offline',
          '来源离线，历史记录暂时无法读取'),
      MozeOpenIssue.historyConflict =>
        t('the same identifier conflicts across workspaces', '同一标识在不同工作区发生冲突'),
      MozeOpenIssue.historyIdentityMismatch => t(
          'the run identity does not match this workspace or conversation',
          '运行标识与当前工作区或会话不匹配'),
      MozeOpenIssue.fileMappingMissing =>
        t('this transfer has no verifiable identity mapping', '这条传输缺少可核对的标识映射'),
      MozeOpenIssue.fileNotFound => t(
          'the file is not on the saving device yet; verify again later',
          '保存端尚未找到文件，可稍后重新核对'),
      MozeOpenIssue.filePermission => t(
          'file permission is missing or expired; reselect or verify again',
          '文件权限不足或已失效，请重新选择或核对'),
      MozeOpenIssue.fileOffline => t(
          'the saving device is offline, so the file result is unverified',
          '保存端离线，文件结果尚未核实'),
      MozeOpenIssue.fileExpired =>
        t('the file verification record expired', '文件核对记录已过期'),
      MozeOpenIssue.fileMismatch =>
        t('the saved file identity or digest does not match', '保存端文件身份或摘要不一致'),
      MozeOpenIssue.fileUnsupported => t(
          'the saving device does not support automatic verification',
          '保存端不支持自动核对'),
      MozeOpenIssue.fileVerifyTimeout =>
        t('verification timed out before the peer answered', '核对在得到另一端答复前超时'),
      MozeOpenIssue.unknown => t('the reason was not classified', '原因尚未归类'),
    };
  }

  static String entryLabel(
      String Function(String en, String zh) t, MozeOpenEntry entry) {
    return switch (entry) {
      MozeOpenEntry.attention => t('Open attention', '打开待处理'),
      MozeOpenEntry.workspaceSwitch => t('Switch workspace', '切换工作区'),
      MozeOpenEntry.devices => t('Devices and access', '设备与授权'),
      MozeOpenEntry.handoffHistory => t('File transfers', '文件交接记录'),
    };
  }

  String lines(String Function(String en, String zh) t) {
    final buffer = StringBuffer()
      ..writeln(t('Why this open did not finish', '本次打开为何失败'))
      ..writeln(t(
          'Local summary: only fixed categories are kept; no message text, titles, paths, identifiers or keys.',
          '本机摘要：仅保留分类结果，不含正文、标题、路径、真实标识或密钥。'));
    for (final stage in MozeOpenStage.values) {
      final record = report.record(stage);
      buffer.writeln(
          '- ${stageLabel(t, stage)}: ${outcomeLabel(t, record.outcome, record.issue)}');
    }
    final primary = report.primaryIncomplete;
    if (primary != null) {
      final issue = report.record(primary).issue;
      buffer.writeln(
          '${t('Next step', '下一步')}: ${entryLabel(t, primary.entry)} · ${issueLabel(t, issue)}');
    }
    return buffer.toString().trimRight();
  }
}
