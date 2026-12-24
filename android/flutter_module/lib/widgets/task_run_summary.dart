import 'package:fl_clash/ui/shape.dart';
import 'package:fl_clash/ui/surface.dart';
import 'package:fl_clash/ui/typography.dart';
import 'package:flutter/services.dart' show PlatformException;
import '../app_icon.dart';
import '../run_delta.dart';
import 'moze_product_components.dart';
import 'package:material_ui/material_ui.dart';
import '../moze_selectable_text.dart';

typedef _Run = Map<String, Object?>;

Map<String, Object?> _map(Object? value) =>
    value is Map ? Map<String, Object?>.from(value) : <String, Object?>{};
List<Map<String, Object?>> _list(Object? value) => value is List
    ? value.whereType<Map>().map((e) => Map<String, Object?>.from(e)).toList()
    : const [];

String _t(BuildContext context, String en, String zh) =>
    Localizations.localeOf(context).languageCode == 'zh' ? zh : en;

String _cleanVersion(Object? raw, String fallback) {
  final value = '${raw ?? ''}'.trim();
  return RegExp(r'^[0-9]{1,6}(?:\.[0-9]{1,6}){0,3}$').hasMatch(value)
      ? value
      : fallback;
}

String _cleanBuild(Object? raw, String fallback) {
  final value = '${raw ?? ''}'.trim();
  return RegExp(r'^[0-9]{1,12}$').hasMatch(value) ? value : fallback;
}

String _cleanDiagnosticStep(Object? raw) => '${raw ?? ''}'
    .replaceAll(RegExp(r'[\x00-\x1F\x7F\u202A-\u202E\u2066-\u2069]'), ' ')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

/// Build the small target map a WorkbenchPage accepts for one-tap entry from
/// chat, a task notice or another deep link. Missing pieces are simply omitted.
Map<String, Object?> mozeTaskRunTarget({
  required String botId,
  required String threadId,
  String? runId,
  String? turnId,
  String? noticeId,
  bool legacyNotice = false,
  String? eventId,
  String? messageId,
}) {
  final target = <String, Object?>{'botId': botId, 'threadId': threadId};
  final cleanRun = runId?.trim();
  final cleanTurn = turnId?.trim();
  if (cleanRun != null && cleanRun.isNotEmpty) target['runId'] = cleanRun;
  if (cleanTurn != null && cleanTurn.isNotEmpty) target['turnId'] = cleanTurn;
  final cleanNotice = noticeId?.trim();
  if (cleanNotice != null && cleanNotice.isNotEmpty) {
    target['noticeId'] = cleanNotice;
    target['fromNotice'] = true;
  }
  final cleanMessage = messageId?.trim();
  if (cleanMessage != null && cleanMessage.isNotEmpty) {
    target['messageId'] = cleanMessage;
  }
  if (legacyNotice) target['legacyNotice'] = true;
  final cleanEvent = eventId?.trim();
  if (cleanEvent != null && cleanEvent.isNotEmpty) target['eventId'] = cleanEvent;
  return target;
}

/// Why a saved task/run target could not be opened. Kept separate so the UI
/// never blurs a deleted task, an offline device, revoked access and a
/// conflicting identifier into one generic failure.
enum MozeTaskOpenIssue { deleted, offline, revoked, conflict }

MozeTaskOpenIssue mozeClassifyTaskOpenIssue(Object error) {
  final text = error is PlatformException
      ? '${error.code} ${error.message ?? ''}'
      : '$error';
  final lower = text.toLowerCase();
  if (lower.contains('conflict') ||
      lower.contains('mismatch') ||
      lower.contains('标识冲突') ||
      lower.contains('不一致') ||
      lower.contains('changed') ||
      lower.contains('reopen') ||
      lower.contains('任务已切换') ||
      lower.contains('工作区已切换')) {
    return MozeTaskOpenIssue.conflict;
  }
  if (lower.contains('revoke') ||
      lower.contains('forbidden') ||
      lower.contains('unauthori') ||
      lower.contains('403') ||
      lower.contains('permission') ||
      lower.contains('grant') ||
      lower.contains('撤权') ||
      lower.contains('撤销') ||
      lower.contains('无权')) {
    return MozeTaskOpenIssue.revoked;
  }
  if (lower.contains('no such') ||
      lower.contains('not found') ||
      lower.contains('404') ||
      lower.contains('deleted') ||
      lower.contains('archived') ||
      lower.contains('missing') ||
      lower.contains('gone') ||
      lower.contains('不存在') ||
      lower.contains('已删除') ||
      lower.contains('归档')) {
    return MozeTaskOpenIssue.deleted;
  }
  return MozeTaskOpenIssue.offline;
}

String mozeTaskOpenIssueText(MozeTaskOpenIssue issue, {required bool zh}) =>
    switch (issue) {
      MozeTaskOpenIssue.deleted => zh
          ? '该任务或对话已删除或归档，无法打开这条定位目标。'
          : 'This task or conversation was deleted or archived, so the saved target cannot be opened.',
      MozeTaskOpenIssue.offline => zh
          ? '当前无法连接该工作区，已保留定位目标。重新连接后再试。'
          : 'This workspace could not be reached. The target is kept; reconnect and try again.',
      MozeTaskOpenIssue.revoked => zh
          ? '本机已无权访问该工作区，请重新连接或配对后再查看。'
          : 'Access to this workspace was revoked. Reconnect or pair this device to view it.',
      MozeTaskOpenIssue.conflict => zh
          ? '保存的标识与当前对话冲突，已停止打开，未显示其他运行。'
          : 'The saved identifiers conflict with this conversation, so nothing was opened and no other run was shown.',
    };

String mozeMissingRunText(String? reason, {required bool zh}) =>
    switch (reason) {
      'deleted' => zh
          ? '该任务或对话已删除或归档，找不到这次运行。'
          : 'This task or conversation was deleted or archived, so the run is gone.',
      'offline' => zh
          ? '工作区当前离线，暂时无法核对更早的运行记录。目标已保留。'
          : 'The workspace is offline, so earlier runs could not be checked. The target is kept.',
      'revoked' => zh
          ? '本机已无权读取该工作区，无法定位这次运行。'
          : 'Access to this workspace was revoked, so this run cannot be located.',
      'conflict' => zh
          ? '运行标识与当前对话冲突，未回退到其他运行。'
          : 'The run identifiers conflict with this conversation, so no other run was substituted.',
      _ => zh
          ? '在已保存的历史中未找到这次运行，原对话与定位目标仍保留。'
          : 'This run was not found in saved history. The task and target are kept.',
    };

/// Copyable diagnostics: only the error category, already-redacted steps and
/// version information. Never run IDs, transcript text, device labels or paths.
String buildTaskRunDiagnostics(
  Map<String, Object?> run, {
  required String appVersion,
  required String buildNumber,
  required String serverVersion,
  bool zh = false,
}) {
  final diagnostics = _map(run['diagnostics']);
  final categoryRaw =
      '${diagnostics['category'] ?? run['failureCategory'] ?? 'unknown'}'
          .trim()
          .toLowerCase();
  final category =
      RegExp(r'^[a-z_]{1,48}$').hasMatch(categoryRaw) ? categoryRaw : 'unknown';
  final steps = <String>[];
  final fromServer = diagnostics['steps'];
  if (fromServer is List) {
    for (final raw in fromServer) {
      final step = _cleanDiagnosticStep(raw);
      if (step.isNotEmpty)
        steps.add(step.length > 180 ? '${step.substring(0, 179)}…' : step);
    }
  } else {
    for (final step in _list(run['steps'])) {
      final label = _cleanDiagnosticStep(step['label']);
      final state = _cleanDiagnosticStep(step['state']);
      if (label.isNotEmpty) {
        steps.add(
            '${steps.length + 1}. $label${state.isEmpty ? '' : ' · $state'}');
      }
    }
  }
  final app = _cleanVersion(appVersion, '0.5.6');
  final build = _cleanBuild(buildNumber, '506');
  final server =
      _cleanVersion(diagnostics['serverVersion'] ?? serverVersion, 'unknown');
  final versionLine = server == 'unknown'
      ? 'Moze $app ($build)'
      : 'Moze $app ($build) · Server $server';
  return [
    zh ? '错误类别：$category' : 'Error category: $category',
    zh ? '步骤：' : 'Steps:',
    if (steps.isEmpty) zh ? '  未记录步骤详情' : '  Step details not received',
    for (final step in steps) '  $step',
    zh ? '版本：$versionLine' : 'Version: $versionLine',
  ].join('\n');
}

String _statusLabel(String? status, bool zh) => switch (status) {
      'failed' => zh ? '失败' : 'Failed',
      'stopped' => zh ? '已停止' : 'Stopped',
      'interrupted' => zh ? '已中断' : 'Interrupted',
      'running' => zh ? '进行中' : 'Running',
      'waiting' => zh ? '等待中' : 'Waiting',
      'done' => zh ? '已完成' : 'Completed',
      _ => zh ? '状态未知' : 'Unknown',
    };

String _failureLabel(String? category, bool zh) => switch (category) {
      'permission_revoked' => zh ? '权限已被撤销' : 'Permission was revoked',
      'network_unreachable' => zh ? '网络不可达' : 'Network could not be reached',
      'model_not_configured' => zh ? '模型未配置' : 'Model is not configured',
      'quota_exhausted' => zh ? '额度不足' : 'Quota is exhausted',
      'file_moved' => zh ? '文件已移动' : 'A required file was moved',
      'user_stopped' => zh ? '你主动停止了这次运行' : 'You stopped this run',
      'unknown' => zh ? '执行因错误中断' : 'The run stopped with an error',
      _ => '',
    };

String _actionLabel(String? id, bool zh) => switch (id) {
      'permissions' => zh ? '打开权限设置' : 'Open permission settings',
      'reconnect' => zh ? '前往重新连接' : 'Reconnect',
      'model' => zh ? '配置模型' : 'Configure model',
      'quota' => zh ? '查看额度与方案' : 'View quota and plan',
      'files' => zh ? '打开文件页' : 'Open Files',
      _ => '',
    };

IconData _actionIcon(String? id) => switch (id) {
      'permissions' => Icons.security_outlined,
      'reconnect' => Icons.wifi_tethering_outlined,
      'model' => Icons.auto_awesome_outlined,
      'quota' => Icons.account_balance_wallet_outlined,
      'files' => Icons.folder_open_outlined,
      _ => Icons.open_in_new,
    };

String _executorLabel(Object? executor, bool zh) {
  final surface = executor is Map ? '${executor['surface'] ?? ''}'.trim() : '';
  final device = executor is Map ? '${executor['device'] ?? ''}'.trim() : '';
  return switch (surface.isEmpty ? device : surface) {
    'local' || 'default' || '' => zh ? '本机' : 'This device',
    'host' || 'paired-host' => zh ? '已配对 Mac' : 'Paired Mac',
    'cloud' => zh ? '云端电脑' : 'Cloud computer',
    'vm' => zh ? '虚拟机' : 'Virtual machine',
    'browser' => zh ? '浏览器' : 'Browser',
    _ => surface.isEmpty ? device : surface,
  };
}

String _elapsedLabel(Object? value, bool zh) {
  if (value is! num || value < 0) return zh ? '未记录' : 'Not recorded';
  final ms = value.round();
  if (ms < 1000) return '$ms ms';
  if (ms < 60000) return '${(ms / 1000).toStringAsFixed(1)} s';
  final seconds = ms ~/ 1000;
  return '${seconds ~/ 60}m ${seconds % 60}s';
}

String _artifactMessage(String? status, bool zh) => switch (status) {
      'available' =>
        zh ? '仍保留在原运行记录中。' : 'Still available in the original run record.',
      'moved' => zh
          ? '文件已移走或删除，原运行记录仍保留；可在文件页查找当前位置。'
          : 'The file was moved or deleted. The run record is kept; check Files for the current copy.',
      'offline' => zh
          ? '保存此文件的设备离线，重新连接后可查看。'
          : 'The device holding this file is offline. Reconnect to view it.',
      'no_permission' => zh
          ? '你已无权访问此文件。'
          : 'You no longer have permission to access this file.',
      _ => zh
          ? '暂时无法核对这个文件，请稍后再试。'
          : 'Could not verify this file right now. Try again later.',
    };

bool _toneError(String? status) =>
    const {'failed', 'interrupted'}.contains(status);

enum MozeRunHistoryScope { current, previous, all }

class TaskRunPanel extends StatelessWidget {
  const TaskRunPanel({
    super.key,
    required this.runs,
    required this.selectedRunId,
    required this.onSelectRun,
    required this.onAction,
    required this.onOpenFiles,
    required this.onViewSource,
    required this.onReloadResult,
    required this.onRetryStep,
    required this.onRetryTask,
    required this.onCopyDiagnostics,
    this.targetId,
    this.locating = false,
    this.locateError,
    this.targetMissing = false,
    this.missingReason,
    this.legacyNotice = false,
    this.onRetryLocate,
    this.onStopLocate,
    this.busy = false,
    this.runScope = MozeRunHistoryScope.all,
    this.anchorRunId,
    this.onSelectScope,
  });

  final List<Map<String, Object?>> runs;
  final String? selectedRunId;
  final ValueChanged<Map<String, Object?>> onSelectRun;
  final Future<void> Function(String route) onAction;
  final Future<void> Function() onOpenFiles;
  final Future<void> Function(
      Map<String, Object?> run, Map<String, Object?> artifact) onViewSource;
  final Future<void> Function(Map<String, Object?> run) onReloadResult;
  final Future<void> Function(Map<String, Object?> run) onRetryStep;
  final Future<void> Function(Map<String, Object?> run) onRetryTask;
  final Future<void> Function(Map<String, Object?> run) onCopyDiagnostics;
  final String? targetId;
  final bool locating;
  final String? locateError;
  final bool targetMissing;
  final String? missingReason;
  final bool legacyNotice;
  final VoidCallback? onRetryLocate;
  final VoidCallback? onStopLocate;
  final bool busy;

  /// Lightweight run-history switcher state owned by the caller.
  final MozeRunHistoryScope runScope;
  final String? anchorRunId;
  final void Function(MozeRunHistoryScope scope, Map<String, Object?>? run)?
      onSelectScope;

  Map<String, Object?>? _findRun(Object? id) {
    for (final run in runs) {
      if (run['id'] == id) return run;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final selected = _findRun(selectedRunId);
    final targeting = legacyNotice ||
        targetMissing ||
        locating ||
        locateError != null ||
        (targetId != null && selected == null);
    if (runs.isEmpty && !targeting) return const SizedBox.shrink();
    final anchor =
        _findRun(anchorRunId) ?? selected ?? (runs.isEmpty ? null : runs.first);
    final anchorIndex = anchor == null ? -1 : runs.indexOf(anchor);
    final previous = anchorIndex >= 0 && anchorIndex + 1 < runs.length
        ? runs[anchorIndex + 1]
        : null;
    final effectiveScope =
        runScope == MozeRunHistoryScope.previous && previous == null
            ? MozeRunHistoryScope.current
            : runScope;
    final displayRun = targeting && selected == null
        ? null
        : switch (effectiveScope) {
            MozeRunHistoryScope.current => anchor,
            MozeRunHistoryScope.previous => previous ?? anchor,
            MozeRunHistoryScope.all => selected ?? anchor,
          };
    final showRows = !targeting || legacyNotice || (targetMissing && selected == null);
    final visibleRuns = showRows
        ? (effectiveScope == MozeRunHistoryScope.all
            ? runs
            : (displayRun == null ? const <_Run>[] : [displayRun]))
        : const <_Run>[];
    void chooseScope(MozeRunHistoryScope scope, _Run? run) {
      final callback = onSelectScope;
      if (callback != null) {
        callback(scope, run);
      } else if (run != null && run['id'] != selectedRunId) {
        onSelectRun(run);
      }
    }

    final earlierOfDisplayed = displayRun == null
        ? null
        : (() {
            final index = runs.indexOf(displayRun);
            return index >= 0 && index + 1 < runs.length
                ? runs[index + 1]
                : null;
          })();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      MozeStyle.divider(context),
      MozeSectionHeader(_t(context, 'Run records', '运行记录')),
      if (targeting) _targetCard(context, zh),
      if (runs.isNotEmpty && showRows)
        Wrap(spacing: 6, runSpacing: 4, children: [
          ChoiceChip(
            key: const ValueKey('run-scope-current'),
            showCheckmark: false,
            selected: effectiveScope == MozeRunHistoryScope.current,
            label: Text(_t(context, 'This run', '本次')),
            onSelected: busy
                ? null
                : (_) => chooseScope(MozeRunHistoryScope.current, anchor),
          ),
          ChoiceChip(
            key: const ValueKey('run-scope-previous'),
            showCheckmark: false,
            selected: effectiveScope == MozeRunHistoryScope.previous,
            label: Text(_t(context, 'Previous', '上次')),
            onSelected: busy || previous == null
                ? null
                : (_) => chooseScope(
                    MozeRunHistoryScope.previous, previous),
          ),
          ChoiceChip(
            key: const ValueKey('run-scope-all'),
            showCheckmark: false,
            selected: effectiveScope == MozeRunHistoryScope.all,
            label: Text(_t(context, 'All runs', '全部运行')),
            onSelected: busy
                ? null
                : (_) => chooseScope(MozeRunHistoryScope.all, displayRun),
          ),
        ]),
      for (final run in visibleRuns)
        _runRow(context, zh, run,
            selected: displayRun?['id'] == run['id'],
            interactive: effectiveScope == MozeRunHistoryScope.all,
            onTap: busy ? null : () => onSelectRun(run)),
      if (displayRun != null) ..._summary(context, zh, displayRun),
      if (displayRun != null && earlierOfDisplayed != null)
        _deltaCard(context, zh, earlierOfDisplayed, displayRun),
      const SizedBox(height: 8),
    ]);
  }

  String _timeLabel(BuildContext context, Object? raw) {
    if (raw is! num || raw <= 0) {
      return _t(context, 'Time not recorded', '未记录时间');
    }
    final at = DateTime.fromMillisecondsSinceEpoch(raw.toInt()).toLocal();
    final loc = MaterialLocalizations.of(context);
    return '${loc.formatShortDate(at)} ${loc.formatTimeOfDay(TimeOfDay.fromDateTime(at), alwaysUse24HourFormat: true)}';
  }

  Widget _runRow(
    BuildContext context,
    bool zh,
    _Run run, {
    required bool selected,
    required bool interactive,
    required VoidCallback? onTap,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final index = runs.indexOf(run);
    final status = run['status'] as String?;
    final artifacts = _list(run['artifacts']).length;
    final title = run['latest'] == true
        ? _t(context, 'Latest run', '最新运行')
        : _t(context, 'Run ${index + 1}', '运行 ${index + 1}');
    final meta = MozeStyle.metadata(context);
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Semantics(
        button: interactive,
        selected: selected,
        child: InkWell(
          key: ValueKey('run-chip-${run['id']}'),
          onTap: interactive ? onTap : null,
          borderRadius: BorderRadius.circular(10),
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              color: selected
                  ? scheme.primaryContainer.withValues(alpha: 0.35)
                  : null,
              border: Border.all(
                color: selected ? scheme.primary : scheme.outlineVariant,
              ),
            ),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: MozeStyle.title(context)),
              const SizedBox(height: 2),
              Wrap(spacing: 8, runSpacing: 2, children: [
                Text(_timeLabel(context, run['startedAt']),
                    key: ValueKey('run-chip-time-${run['id']}'), style: meta),
                Text(_executorLabel(run['executor'], zh),
                    key: ValueKey('run-chip-device-${run['id']}'), style: meta),
                Text(_statusLabel(status, zh),
                    key: ValueKey('run-chip-result-${run['id']}'), style: meta),
                Text(zh ? '产物 · $artifacts' : 'Artifacts · $artifacts',
                    key: ValueKey('run-chip-artifacts-${run['id']}'),
                    style: meta),
              ]),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _deltaCard(
    BuildContext context,
    bool zh,
    _Run earlier,
    _Run later,
  ) {
    final delta = mozeCompareRuns(earlier, later);
    final scheme = Theme.of(context).colorScheme;
    final meta = MozeStyle.metadata(context);
    final earlierFacts =
        '${_t(context, 'Previous', '上次')}: ${_statusLabel(delta.earlierStatus, zh)} · ${_t(context, 'artifacts', '产物')} ${delta.earlierArtifactCount}';
    final laterFacts =
        '${_t(context, 'This run', '本次')}: ${_statusLabel(delta.laterStatus, zh)} · ${_t(context, 'artifacts', '产物')} ${delta.laterArtifactCount}';
    List<String> clean(List<String> values) => [
          for (final value in values)
            if (value.trim().isNotEmpty) value,
        ];
    final newlySucceeded = clean(delta.newlySucceeded);
    final stillFailed = clean(delta.stillFailed);
    final newlyFailed = clean(delta.newlyFailed);
    final newArtifacts = clean(delta.newArtifacts);
    final rewritten = clean(delta.rewrittenArtifacts);
    final issue = switch (delta.issue) {
      MozeRunDeltaIssue.none => '',
      MozeRunDeltaIssue.sameRun =>
        _t(context, 'the same run cannot be compared', '同一次运行无法前后对比'),
      MozeRunDeltaIssue.missingIdentity =>
        _t(context, 'a run identity is missing', '缺少运行标识'),
      MozeRunDeltaIssue.notTerminal =>
        _t(context, 'a run is not settled yet', '有运行尚未结束'),
      MozeRunDeltaIssue.missingTime =>
        _t(context, 'run timestamps are incomplete', '运行时间记录不完整'),
      MozeRunDeltaIssue.unclearOrder =>
        _t(context, 'the before/after order is unclear', '前后顺序不明确'),
      MozeRunDeltaIssue.overlapping =>
        _t(context, 'the runs overlap in time', '两次运行时间重叠'),
    };
    final nothingChanged = newlySucceeded.isEmpty &&
        stillFailed.isEmpty &&
        newlyFailed.isEmpty &&
        newArtifacts.isEmpty &&
        rewritten.isEmpty;
    return Card(
      key: const ValueKey('run-delta-card'),
      margin: const EdgeInsets.only(top: 8),
      elevation: 0,
      shape: AppShape.md,
      color: context.raisedSurfaceLevel.colorOf(scheme),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(_t(context, 'Compared with previous run', '与上次相比'),
              style: AppTextStyle.subheadline.of(context, emphasized: true)),
          const SizedBox(height: 4),
          Text('$earlierFacts\n$laterFacts',
              key: const ValueKey('run-delta-facts'), style: meta),
          if (delta.verifiable) ...[
            const SizedBox(height: 8),
            if (newlySucceeded.isNotEmpty)
              Text(
                  '${_t(context, 'Newly succeeded', '新成功')}: ${newlySucceeded.join(', ')}',
                  key: const ValueKey('run-delta-new-success')),
            if (stillFailed.isNotEmpty)
              Text(
                  '${_t(context, 'Still failed', '仍失败')}: ${stillFailed.join(', ')}',
                  key: const ValueKey('run-delta-still-failed')),
            if (newlyFailed.isNotEmpty)
              Text(
                  '${_t(context, 'Newly failed', '新失败')}: ${newlyFailed.join(', ')}',
                  key: const ValueKey('run-delta-new-failed')),
            if (newArtifacts.isNotEmpty)
              Text(
                  '${_t(context, 'New artifacts', '新增产物')}: ${newArtifacts.join(', ')}',
                  key: const ValueKey('run-delta-new-artifacts')),
            if (rewritten.isNotEmpty)
              Text(
                  '${_t(context, 'Regenerated files', '同名重新生成')}: ${rewritten.join(', ')}',
                  key: const ValueKey('run-delta-rewritten')),
            if (nothingChanged)
              Text(
                  _t(context,
                      'No structured step or artifact changes were recorded.',
                      '未记录到结构化步骤或产物变化。'),
                  key: const ValueKey('run-delta-none'),
                  style: meta),
          ] else
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                _t(
                    context,
                    'Cannot verify whether these two runs are a before/after pair ($issue); each run shows only its own facts.',
                    '无法确认这两次运行的前后关系（$issue），仅显示各自事实。'),
                key: const ValueKey('run-delta-unverified'),
                style: meta,
              ),
            ),
        ]),
      ),
    );
  }

  Widget _targetCard(BuildContext context, bool zh) {
    final scheme = Theme.of(context).colorScheme;
    final target = targetId ?? '';
    final style = MozeStyle.metadata(context);
    return Card(
      key: const ValueKey('run-target-status'),
      margin: const EdgeInsets.only(top: 8, bottom: 8),
      elevation: 0,
      shape: AppShape.md,
      color: context.raisedSurfaceLevel.colorOf(scheme),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (legacyNotice) ...[
            Text(
              _t(
                context,
                'This old notification did not record which run. Pick the run below.',
                '这条旧通知没有记录具体是哪次运行，请在下方选择。',
              ),
              key: const ValueKey('run-legacy-notice'),
              style: style,
            ),
            const SizedBox(height: 6),
          ],
          if (locating) ...[
            const LinearProgressIndicator(),
            const SizedBox(height: 8),
            Text(
              _t(context, 'Loading earlier records to locate this run…',
                  '正在加载更早记录以定位本次运行…'),
              style: style,
            ),
            if (onStopLocate != null)
              TextButton.icon(
                key: const ValueKey('stop-locate-run'),
                onPressed: onStopLocate,
                icon: const Icon(Icons.stop_circle_outlined, size: 18),
                label: Text(_t(context, 'Stop loading', '停止加载')),
              ),
          ] else if (locateError != null) ...[
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Icon(Icons.warning_amber_rounded, size: 18, color: scheme.error),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  _t(
                      context,
                      'Earlier records could not be loaded. The target is kept.',
                      '更早记录加载失败，已保留定位目标。'),
                  style: style.copyWith(color: scheme.error),
                ),
              ),
            ]),
            if (missingReason != null)
              Text(
                mozeMissingRunText(missingReason,
                    zh: _t(context, 'en', 'zh') == 'zh'),
                key: const ValueKey('run-locate-reason'),
                style: style,
              ),
            const SizedBox(height: 4),
            Text(locateError!, style: style),
          ] else if (targetMissing) ...[
            Text(
              mozeMissingRunText(missingReason,
                  zh: _t(context, 'en', 'zh') == 'zh'),
              key: const ValueKey('run-target-missing'),
              style: style,
            ),
          ],
          if (!legacyNotice && target.isNotEmpty) ...[
            const SizedBox(height: 4),
            MozeSelectableText(
              _t(context, 'Target run: $target', '目标运行：$target'),
              style: style,
            ),
          ],
          if (!locating && onRetryLocate != null)
            TextButton.icon(
              key: const ValueKey('retry-locate-run'),
              onPressed: busy ? null : onRetryLocate,
              icon: const Icon(Icons.refresh, size: 18),
              label: Text(_t(context, 'Retry loading history', '重试加载历史')),
            ),
        ]),
      ),
    );
  }

  List<Widget> _summary(BuildContext context, bool zh, _Run run) {
    final scheme = Theme.of(context).colorScheme;
    final status = run['status'] as String?;
    final category = run['failureCategory'] as String?;
    final failureLabel = _failureLabel(category, zh);
    final failedStep = _map(run['failedStep']);
    final lastSuccess = _map(run['lastSuccessfulStep']);
    final stepsKnown = run['stepsKnown'] == true;
    final artifacts = _list(run['artifacts']);
    final retry = _map(run['retry']);
    final reread = _map(retry['reread']);
    final stepRetry = _map(retry['step']);
    final taskRetry = _map(retry['task']);
    final action = _map(run['failureAction']);
    final actionId = action['id'] as String?;
    final actionRoute = action['route'] as String?;
    final actionLabel = _actionLabel(actionId, zh);
    final verifyFirst = retry['verifyFirst'] == true;
    final anyRetryButton = reread['enabled'] == true ||
        stepRetry['enabled'] == true ||
        taskRetry['enabled'] == true;
    final isProblem =
        const {'failed', 'stopped', 'interrupted'}.contains(status);
    final meta = MozeStyle.metadata(context);
    final missingSteps = zh ? '未收到步骤详情' : 'Step details not received';
    final failedValue =
        failedStep.isNotEmpty ? '${failedStep['label'] ?? ''}' : (missingSteps);
    final lastValue = lastSuccess.isNotEmpty
        ? '${lastSuccess['label'] ?? ''}'
        : (stepsKnown ? (zh ? '无' : 'None') : missingSteps);
    final showFailed = status == 'failed' ||
        status == 'interrupted' ||
        (status == 'stopped' && failedStep.isNotEmpty);
    return [
      Card(
        margin: const EdgeInsets.only(top: 8),
        elevation: 0,
        shape: AppShape.md,
        color: context.raisedSurfaceLevel.colorOf(scheme),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Wrap(
                spacing: 8,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  MozeStatusLabel(
                    _statusLabel(status, zh),
                    tone: _toneError(status)
                        ? MozeTone.error
                        : status == 'stopped'
                            ? MozeTone.neutral
                            : status == 'done'
                                ? MozeTone.active
                                : MozeTone.attention,
                    icon: _toneError(status)
                        ? Icons.error_outline
                        : status == 'stopped'
                            ? Icons.stop_circle_outlined
                            : status == 'done'
                                ? Icons.check_circle_outline
                                : Icons.schedule_outlined,
                  ),
                  if (run['latest'] == true)
                    Text(_t(context, 'Latest', '最新'), style: meta),
                ]),
            if (failureLabel.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                _t(context, 'Failure cause', '失败原因'),
                style: meta,
              ),
              Text(failureLabel,
                  style:
                      AppTextStyle.subheadline.of(context, emphasized: true)),
            ],
            const SizedBox(height: 8),
            if (showFailed) ...[
              Text(_t(context, 'Failed step', '失败步骤'), style: meta),
              Text(
                failedValue,
                key: const ValueKey('run-failed-step'),
                style: AppTextStyle.subheadline
                    .of(context, emphasized: true)
                    .copyWith(color: scheme.error),
              ),
              const SizedBox(height: 6),
            ],
            Text(_t(context, 'Last successful step', '最后成功步骤'), style: meta),
            Text(
              lastValue,
              key: const ValueKey('run-last-success'),
              style: AppTextStyle.subheadline.of(context),
            ),
            const SizedBox(height: 6),
            Wrap(spacing: 16, runSpacing: 4, children: [
              Text(
                  _t(context, 'Elapsed: ${_elapsedLabel(run['elapsedMs'], zh)}',
                      '已耗时：${_elapsedLabel(run['elapsedMs'], zh)}'),
                  style: meta),
              Text(
                  _t(
                      context,
                      'Executor device: ${_executorLabel(run['executor'], zh)}',
                      '执行设备：${_executorLabel(run['executor'], zh)}'),
                  style: meta),
            ]),
            if (actionLabel.isNotEmpty &&
                actionRoute != null &&
                actionRoute.isNotEmpty) ...[
              const SizedBox(height: 10),
              OutlinedButton.icon(
                key: const ValueKey('run-failure-action'),
                onPressed: busy ? null : () => onAction(actionRoute),
                icon: Icon(_actionIcon(actionId), size: 18),
                label: Text(actionLabel),
              ),
            ],
            if (verifyFirst) ...[
              const SizedBox(height: 10),
              Text(
                _t(
                  context,
                  'A side-effecting step has an unconfirmed result. Reload the result to verify first; it will not be replayed automatically.',
                  '有副作用的步骤结果尚未确认，请先重新读取结果核实，不会自动重放。',
                ),
                key: const ValueKey('run-verify-first'),
                style: meta.copyWith(color: scheme.error),
              ),
            ],
            if (anyRetryButton) ...[
              const SizedBox(height: 10),
              Wrap(spacing: 8, runSpacing: 8, children: [
                if (reread['enabled'] == true)
                  OutlinedButton.icon(
                    key: const ValueKey('run-reread'),
                    onPressed: busy ? null : () => onReloadResult(run),
                    icon: const Icon(Icons.refresh, size: 18),
                    label: Text(_t(context, 'Reload result', '重新读取结果')),
                  ),
                if (stepRetry['enabled'] == true)
                  FilledButton.tonalIcon(
                    key: const ValueKey('run-retry-step'),
                    onPressed: busy ? null : () => onRetryStep(run),
                    icon: const Icon(Icons.replay, size: 18),
                    label: Text(_t(context, 'Retry this step', '重试此步')),
                  ),
                if (taskRetry['enabled'] == true)
                  FilledButton.tonalIcon(
                    key: const ValueKey('run-retry-task'),
                    onPressed: busy ? null : () => onRetryTask(run),
                    icon: const Icon(Icons.restart_alt, size: 18),
                    label: Text(
                        _t(context, 'Run the whole task again', '重新执行整个任务')),
                  ),
              ]),
            ] else if (isProblem) ...[
              const SizedBox(height: 8),
              Text(
                  _t(context, 'Safe retry is not available for this run.',
                      '暂不提供安全重试。'),
                  style: meta),
            ],
            if (category != null && category.isNotEmpty) ...[
              const SizedBox(height: 4),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton.icon(
                  key: const ValueKey('run-copy-diagnostics'),
                  onPressed: busy ? null : () => onCopyDiagnostics(run),
                  icon: const Icon(Icons.copy_all_outlined, size: 18),
                  label: Text(_t(context, 'Copy diagnostics', '复制诊断')),
                ),
              ),
            ],
          ]),
        ),
      ),
      const SizedBox(height: 10),
      Text(
          '${_t(context, 'Available artifacts', '可用产物')} · ${artifacts.length}',
          style: AppTextStyle.subheadline.of(context, emphasized: true)),
      if (artifacts.isEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(
              _t(context, 'No artifacts recorded for this run.',
                  '这次运行没有记录到产物。'),
              style: meta),
        ),
      for (final artifact in artifacts)
        Card(
          key: ValueKey('run-artifact-${artifact['id']}'),
          margin: const EdgeInsets.only(top: 8),
          elevation: 0,
          shape: AppShape.md,
          color: context.raisedSurfaceLevel.colorOf(scheme),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                AppIcon(switch (artifact['kind']) {
                  'image' => Icons.image_outlined,
                  'audio' => Icons.audiotrack_outlined,
                  _ => Icons.insert_drive_file_outlined,
                }),
                const SizedBox(width: 8),
                Expanded(
                  child: Text('${artifact['name'] ?? ''}',
                      style: AppTextStyle.subheadline
                          .of(context, emphasized: true),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis),
                ),
              ]),
              const SizedBox(height: 4),
              Text(_artifactMessage(artifact['status'] as String?, zh),
                  style: meta),
              Wrap(spacing: 4, runSpacing: 4, children: [
                TextButton.icon(
                  key: ValueKey('run-artifact-source-${artifact['id']}'),
                  onPressed: busy ? null : () => onViewSource(run, artifact),
                  icon: const Icon(Icons.chat_bubble_outline, size: 18),
                  label: Text(_t(context, 'View source', '查看来源')),
                ),
                TextButton.icon(
                  key: ValueKey('run-artifact-files-${artifact['id']}'),
                  onPressed: busy ? null : onOpenFiles,
                  icon: const Icon(Icons.folder_outlined, size: 18),
                  label: Text(_t(context, 'Open Files', '打开文件页')),
                ),
              ]),
            ]),
          ),
        ),
    ];
  }
}
