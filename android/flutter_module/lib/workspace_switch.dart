import 'dart:async';

import 'workspace_resume.dart';

export 'workspace_resume.dart';

// ---------------------------------------------------------------------------
// Workspace switch preview and confirmation (506 items 24-25).
//
// The preview is a pure read-only snapshot. Nothing in this file clears or
// mutates the current workspace; only [MozeWorkspaceSwitchController.confirm]
// may hand a verified target to the host's commit callback, once.
// ---------------------------------------------------------------------------

enum MozeSwitchImpactKind {
  drafts,
  queuedSends,
  uploads,
  runningTasks,
  remoteSessions,
  composing,
}

enum MozeSwitchOutcome { continues, pauses, needsHandling }

String mozeSwitchOutcomeLabel(MozeSwitchOutcome outcome, bool zh) =>
    switch (outcome) {
      MozeSwitchOutcome.continues => zh ? '继续' : 'Continues',
      MozeSwitchOutcome.pauses => zh ? '暂停' : 'Pauses',
      MozeSwitchOutcome.needsHandling => zh ? '需先处理' : 'Needs handling first',
    };

extension MozeSwitchImpactKindX on MozeSwitchImpactKind {
  /// Active uploads and live remote-control sessions must be handled before
  /// leaving: switching would tear their UI down mid-flight.
  bool get blocksSwitch =>
      this == MozeSwitchImpactKind.uploads ||
      this == MozeSwitchImpactKind.remoteSessions;

  MozeSwitchOutcome get outcome => switch (this) {
        MozeSwitchImpactKind.drafts ||
        MozeSwitchImpactKind.queuedSends ||
        MozeSwitchImpactKind.composing =>
          MozeSwitchOutcome.pauses,
        MozeSwitchImpactKind.runningTasks => MozeSwitchOutcome.continues,
        MozeSwitchImpactKind.uploads ||
        MozeSwitchImpactKind.remoteSessions =>
          MozeSwitchOutcome.needsHandling,
      };

  String title(bool zh) => switch (this) {
        MozeSwitchImpactKind.drafts => zh ? '未保存草稿' : 'Unsaved drafts',
        MozeSwitchImpactKind.queuedSends =>
          zh ? '待发送消息' : 'Messages waiting to send',
        MozeSwitchImpactKind.uploads => zh ? '正在传输的文件' : 'Active file transfers',
        MozeSwitchImpactKind.runningTasks => zh ? '运行中的任务' : 'Running tasks',
        MozeSwitchImpactKind.remoteSessions =>
          zh ? '远控会话' : 'Remote control sessions',
        MozeSwitchImpactKind.composing =>
          zh ? '输入法拼音组合中' : 'IME composition in progress',
      };

  String detail(bool zh) => switch (this) {
        MozeSwitchImpactKind.drafts => zh
            ? '草稿只保留在本机所属工作区，不会自动发送。'
            : 'Drafts stay on this device for their workspace and are never sent automatically.',
        MozeSwitchImpactKind.queuedSends => zh
            ? '消息留在原工作区发送队列中，离开期间暂停发送。'
            : 'Messages stay queued for their workspace and pause while you are away.',
        MozeSwitchImpactKind.uploads => zh
            ? '请先完成或停止传输再切换。'
            : 'Finish or stop active transfers before switching.',
        MozeSwitchImpactKind.runningTasks => zh
            ? '任务继续在原设备运行，结果保留在原工作区。'
            : 'Tasks keep running on their device; results stay in that workspace.',
        MozeSwitchImpactKind.remoteSessions => zh
            ? '请先结束远控会话再切换，之后不会自动恢复远控。'
            : 'End remote control sessions before switching. Control is not restored automatically.',
        MozeSwitchImpactKind.composing => zh
            ? '切换前确认是否保存当前输入，不会自动发送或重放按键。'
            : 'Confirm whether to save this input before switching. Nothing is sent or replayed automatically.',
      };
}

class MozeSwitchImpactItem {
  const MozeSwitchImpactItem({required this.kind, required this.count});
  final MozeSwitchImpactKind kind;
  final int count;
}

/// Counts of local work that a workspace switch would affect. Empty means the
/// switch stays a single step with no extra dialog.
class MozeSwitchImpact {
  const MozeSwitchImpact._(this.items);

  factory MozeSwitchImpact.fromItems(Iterable<MozeSwitchImpactItem> items) {
    final byKind = <MozeSwitchImpactKind, int>{};
    for (final item in items) {
      if (item.count <= 0) continue;
      final next = (byKind[item.kind] ?? 0) + item.count;
      byKind[item.kind] = next > 999 ? 999 : next;
    }
    return MozeSwitchImpact._(List.unmodifiable([
      for (final kind in MozeSwitchImpactKind.values)
        if (byKind[kind] case final count?)
          MozeSwitchImpactItem(kind: kind, count: count),
    ]));
  }

  factory MozeSwitchImpact.collect({
    int drafts = 0,
    int queuedSends = 0,
    int uploads = 0,
    int runningTasks = 0,
    int remoteSessions = 0,
    int composing = 0,
  }) =>
      MozeSwitchImpact.fromItems([
        MozeSwitchImpactItem(
            kind: MozeSwitchImpactKind.drafts, count: drafts < 0 ? 0 : drafts),
        MozeSwitchImpactItem(
            kind: MozeSwitchImpactKind.queuedSends,
            count: queuedSends < 0 ? 0 : queuedSends),
        MozeSwitchImpactItem(
            kind: MozeSwitchImpactKind.uploads, count: uploads < 0 ? 0 : uploads),
        MozeSwitchImpactItem(
            kind: MozeSwitchImpactKind.runningTasks,
            count: runningTasks < 0 ? 0 : runningTasks),
        MozeSwitchImpactItem(
            kind: MozeSwitchImpactKind.remoteSessions,
            count: remoteSessions < 0 ? 0 : remoteSessions),
        MozeSwitchImpactItem(
            kind: MozeSwitchImpactKind.composing,
            count: composing < 0 ? 0 : composing),
      ]);

  static const empty = MozeSwitchImpact._(<MozeSwitchImpactItem>[]);

  final List<MozeSwitchImpactItem> items;
  bool get isEmpty => items.isEmpty;
  bool get needsConfirmation => !isEmpty;
  bool get hasBlocking => items.any((item) => item.kind.blocksSwitch);
  int countOf(MozeSwitchImpactKind kind) => items
      .where((item) => item.kind == kind)
      .fold(0, (sum, item) => sum + item.count);
}

enum MozeSwitchTargetState { ready, offline, revoked, unpaired, busy, changed }

String mozeSwitchTargetStateLabel(MozeSwitchTargetState state, bool zh) =>
    switch (state) {
      MozeSwitchTargetState.ready => '',
      MozeSwitchTargetState.offline => zh ? '这台设备当前离线。' : 'This device is offline.',
      MozeSwitchTargetState.revoked =>
        zh ? '授权已撤销或过期，请重新授权。' : 'Access was revoked or expired. Authorize it again.',
      MozeSwitchTargetState.unpaired =>
        zh ? '此设备已解除配对。' : 'This device is no longer paired.',
      MozeSwitchTargetState.busy =>
        zh ? '目标设备正在切换或忙碌。' : 'The destination is busy switching.',
      MozeSwitchTargetState.changed =>
        zh ? '在你确认期间工作区已发生变化。' : 'The workspace changed while you were deciding.',
    };

class MozeSwitchTarget {
  const MozeSwitchTarget({
    this.computerId,
    required this.label,
    this.state = MozeSwitchTargetState.ready,
  });

  /// Null/empty means this phone's local workspace.
  final String? computerId;
  final String label;
  final MozeSwitchTargetState state;

  bool get isLocal => computerId == null || computerId!.isEmpty;
  String get scope => isLocal ? 'local' : 'mac:$computerId';
  static final _macId = RegExp(r'^[A-Za-z0-9_-]{1,80}$');
  bool get isValid => isLocal || _macId.hasMatch(computerId!);
  String displayName(bool zh) =>
      isLocal ? (zh ? '本机工作区' : 'This device') : label;

  MozeSwitchTarget copyWith({String? label, MozeSwitchTargetState? state}) =>
      MozeSwitchTarget(
        computerId: computerId,
        label: label ?? this.label,
        state: state ?? this.state,
      );
}

class MozeSwitchPreview {
  const MozeSwitchPreview({
    required this.generation,
    required this.from,
    required this.to,
    required this.impact,
    this.input,
    this.resume,
  });

  final int generation;
  final MozeSwitchTarget from;
  final MozeSwitchTarget to;
  final MozeSwitchImpact impact;

  /// Optional unfinished-input protection (drafts, attachments, uploads and
  /// IME composition) shown as an explicit save choice in the dialog.
  final MozeSwitchInputProtection? input;

  /// Optional "continue last reading" card for the workspace being left.
  final MozeResumeCardModel? resume;

  bool get sameTarget => from.scope == to.scope;
  bool get targetReady => to.state == MozeSwitchTargetState.ready;
  bool get alreadyThere => sameTarget;
  bool get inputBlocked => input?.blocked == true;
  bool get needsConfirmation => !sameTarget &&
      (impact.needsConfirmation ||
          (input?.hasUnfinishedInput ?? false) ||
          inputBlocked ||
          !targetReady);
  bool get canConfirm =>
      !sameTarget && targetReady && !impact.hasBlocking && !inputBlocked;
}

enum MozeSwitchResultStatus {
  switched,
  cancelled,
  noChange,
  targetUnavailable,
  changedDuringPreview,
  blockedByImpact,
  notPending,
  commitFailed,
  saveFailed,
}

String mozeSwitchResultMessage(MozeSwitchResultStatus status, bool zh) =>
    switch (status) {
      MozeSwitchResultStatus.switched => zh ? '已切换工作区。' : 'Switched workspace.',
      MozeSwitchResultStatus.cancelled => zh
          ? '已取消切换，原工作区保持不变。'
          : 'Switch cancelled. You stayed in the current workspace.',
      MozeSwitchResultStatus.noChange => zh ? '已在该工作区。' : 'Already in that workspace.',
      MozeSwitchResultStatus.targetUnavailable => zh
          ? '目标设备离线或授权已失效，仍留在原工作区。'
          : 'The destination is offline or no longer authorized. You stayed in the current workspace.',
      MozeSwitchResultStatus.changedDuringPreview => zh
          ? '确认期间收到新通知或状态变化，未切换。'
          : 'A notification or change arrived while you were deciding. Nothing was switched.',
      MozeSwitchResultStatus.blockedByImpact => zh
          ? '请先处理正在进行的传输或远控会话。'
          : 'Handle active transfers or remote control sessions first.',
      MozeSwitchResultStatus.notPending => zh
          ? '这次切换已失效，请重新选择。'
          : 'This switch request is no longer current. Choose the destination again.',
      MozeSwitchResultStatus.commitFailed => zh
          ? '切换没有完成，仍留在原工作区。'
          : 'The switch did not complete. You stayed in the current workspace.',
      MozeSwitchResultStatus.saveFailed => zh
          ? '未能保存未完成的输入，已留在原工作区。'
          : 'Could not save unfinished input. You stayed in the current workspace.',
    };

class MozeSwitchResult {
  const MozeSwitchResult(this.status, {this.preview});
  final MozeSwitchResultStatus status;
  final MozeSwitchPreview? preview;
  bool get switched => status == MozeSwitchResultStatus.switched;
}

/// Two-phase switch gate:
/// 1. [begin] captures a read-only preview; the current page stays untouched.
/// 2. [confirm] is called only after explicit user confirmation. It re-verifies
///    that the target is still ready and that no external event invalidated the
///    preview, then invokes [commit] at most once.
class MozeWorkspaceSwitchController {
  int _generation = 0;
  MozeSwitchPreview? _pending;

  int get generation => _generation;
  MozeSwitchPreview? get pending => _pending;

  MozeSwitchPreview begin({
    required MozeSwitchTarget from,
    required MozeSwitchTarget to,
    required MozeSwitchImpact impact,
    MozeSwitchInputProtection? input,
    MozeResumeCardModel? resume,
  }) {
    final preview = MozeSwitchPreview(
      generation: ++_generation,
      from: from,
      to: to,
      impact: impact,
      input: input,
      resume: resume,
    );
    _pending = preview;
    return preview;
  }

  void cancel(MozeSwitchPreview preview) {
    if (_pending?.generation == preview.generation) _pending = null;
  }

  /// A notification, deep link, grant change or workspace change arrived.
  /// A preview built before it can never commit afterwards.
  void noteExternalEvent() {
    _generation++;
    _pending = null;
  }

  Future<MozeSwitchResult> confirm(
    MozeSwitchPreview preview, {
    required Future<MozeSwitchTarget?> Function(MozeSwitchTarget target)
        verifyTarget,
    required Future<bool> Function(MozeSwitchTarget target) commit,
  }) async {
    final pending = _pending;
    if (pending == null || pending.generation != preview.generation) {
      return MozeSwitchResult(
          preview.generation != _generation
              ? MozeSwitchResultStatus.changedDuringPreview
              : MozeSwitchResultStatus.notPending,
          preview: preview);
    }
    if (preview.sameTarget) {
      _pending = null;
      return MozeSwitchResult(MozeSwitchResultStatus.noChange,
          preview: preview);
    }
    if (!preview.targetReady) {
      _pending = null;
      return MozeSwitchResult(MozeSwitchResultStatus.targetUnavailable,
          preview: preview);
    }
    if (preview.impact.hasBlocking) {
      _pending = null;
      return MozeSwitchResult(MozeSwitchResultStatus.blockedByImpact,
          preview: preview);
    }
    MozeSwitchTarget? verified;
    try {
      verified = await verifyTarget(preview.to);
    } catch (_) {
      verified = null;
    }
    if (_pending?.generation != preview.generation ||
        _generation != preview.generation) {
      _pending = null;
      return MozeSwitchResult(MozeSwitchResultStatus.changedDuringPreview,
          preview: preview);
    }
    _pending = null;
    if (verified == null ||
        verified.state != MozeSwitchTargetState.ready ||
        verified.scope != preview.to.scope) {
      return MozeSwitchResult(MozeSwitchResultStatus.targetUnavailable,
          preview: preview);
    }
    var ok = false;
    try {
      ok = await commit(verified);
    } catch (_) {
      ok = false;
    }
    return MozeSwitchResult(
        ok ? MozeSwitchResultStatus.switched : MozeSwitchResultStatus.commitFailed,
        preview: preview);
  }
}

/// Result of the switch dialog: whether the person confirmed, and whether the
/// unfinished input should be saved before leaving.
class MozeSwitchDialogChoice {
  const MozeSwitchDialogChoice({required this.confirmed, this.saveInput = false});
  final bool confirmed;
  final bool saveInput;
  static const cancel = MozeSwitchDialogChoice(confirmed: false);
}

class MozeSwitchFlowResult {
  const MozeSwitchFlowResult(
    this.result, {
    this.sceneSaved = false,
    this.sceneSaveStatus,
  });

  final MozeSwitchResult result;
  final bool sceneSaved;
  final MozeSceneSaveStatus? sceneSaveStatus;
  MozeSwitchResultStatus get status => result.status;
  bool get switched => result.switched;
  bool get saveFailed => status == MozeSwitchResultStatus.saveFailed;
  MozeSwitchPreview? get preview => result.preview;
  String message(bool zh) => mozeSwitchResultMessage(result.status, zh);
}

/// End-to-end manual/explicit switch flow (507 item 17): preview -> explicit
/// confirmation (including the save-unfinished-input choice) -> verify ->
/// persist leaving scene -> commit. A failed save, verification or commit never
/// mutates the original scene and always explains why.
extension MozeWorkspaceSwitchFlow on MozeWorkspaceSwitchController {
  Future<MozeSwitchFlowResult> switchWorkspace({
    required MozeWorkspaceResumeController resume,
    required MozeSwitchTarget from,
    required MozeSwitchTarget to,
    required MozeSwitchImpact impact,
    required Future<MozeSwitchDialogChoice?> Function(MozeSwitchPreview preview)
        confirmDialog,
    required Future<MozeSwitchTarget?> Function(MozeSwitchTarget target)
        verifyTarget,
    required Future<bool> Function(MozeSwitchTarget target) commit,
    Future<bool> Function()? saveUnfinishedInput,
    MozeLiveScene? scene,
    MozeResumeCardModel? resumeCard,
    bool explicit = false,
  }) async {
    final effectiveScene = scene ?? resume.liveSceneProvider?.call();
    final input = MozeSwitchInputProtection.fromScene(
      effectiveScene,
      impactDrafts: impact.countOf(MozeSwitchImpactKind.drafts),
      uploads: impact.countOf(MozeSwitchImpactKind.uploads),
    );
    final draftCount = input.drafts;
    final normalizedImpact = MozeSwitchImpact.fromItems([
      for (final item in impact.items)
        if (item.kind != MozeSwitchImpactKind.drafts &&
            item.kind != MozeSwitchImpactKind.composing)
          item,
      if (draftCount > 0)
        MozeSwitchImpactItem(
            kind: MozeSwitchImpactKind.drafts, count: draftCount),
      if (input.composing)
        const MozeSwitchImpactItem(
            kind: MozeSwitchImpactKind.composing, count: 1),
    ]);
    final preview = begin(
      from: from,
      to: to,
      impact: normalizedImpact,
      input: input.hasAny ? input : null,
      resume: resumeCard,
    );
    if (preview.sameTarget) {
      cancel(preview);
      return MozeSwitchFlowResult(
          MozeSwitchResult(MozeSwitchResultStatus.noChange, preview: preview));
    }
    var choice = const MozeSwitchDialogChoice(confirmed: true);
    if (preview.needsConfirmation) {
      MozeSwitchDialogChoice? dialog;
      try {
        dialog = await confirmDialog(preview);
      } catch (_) {
        dialog = null;
      }
      if (dialog == null || !dialog.confirmed) {
        cancel(preview);
        return MozeSwitchFlowResult(MozeSwitchResult(
            MozeSwitchResultStatus.cancelled,
            preview: preview));
      }
      choice = dialog;
    }
    if (input.saveRequired) {
      if (!input.savable) {
        cancel(preview);
        return MozeSwitchFlowResult(MozeSwitchResult(
            MozeSwitchResultStatus.saveFailed,
            preview: preview));
      }
      if (choice.saveInput) {
        var saved = false;
        if (saveUnfinishedInput != null) {
          try {
            saved = await saveUnfinishedInput();
          } catch (_) {
            saved = false;
          }
        }
        if (!saved) {
          cancel(preview);
          return MozeSwitchFlowResult(MozeSwitchResult(
              MozeSwitchResultStatus.saveFailed,
              preview: preview));
        }
      }
    }
    // The person's choice fences every older asynchronous restore from here.
    if (explicit) {
      resume.noteExplicitTarget(scope: to.scope);
    } else {
      resume.noteManualChoice(scope: to.scope);
    }
    var sceneSaved = false;
    MozeSceneSaveStatus? sceneStatus;
    final result = await confirm(
      preview,
      verifyTarget: verifyTarget,
      commit: (target) async {
        if (effectiveScene != null) {
          final leaving = effectiveScene.scope == from.scope
              ? effectiveScene
              : effectiveScene.copyWith(scope: from.scope);
          final save = await resume.recordLeave(scene: leaving);
          sceneSaved = save.saved;
          sceneStatus = save.status;
        }
        return commit(target);
      },
    );
    if (result.switched) {
      resume.setActiveScope(to.scope);
      resume.noteManualChoice(scope: to.scope);
    } else if (!explicit) {
      // Failed switch: stay in the original scene; the manual choice still
      // fences older asynchronous restores.
      resume.setActiveScope(from.scope);
      resume.noteManualChoice(scope: from.scope);
    }
    return MozeSwitchFlowResult(
      result,
      sceneSaved: sceneSaved,
      sceneSaveStatus: sceneStatus,
    );
  }
}
