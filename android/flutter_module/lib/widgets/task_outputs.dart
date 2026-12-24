import 'dart:async';

import 'package:fl_clash/ui/shape.dart';
import 'package:fl_clash/ui/surface.dart';
import 'package:fl_clash/ui/typography.dart';
import '../app_icon.dart';
import '../features/v060/v060.dart';
import '../handoff_history.dart';
import '../task_artifact_handoff.dart';
import 'moze_handoff_history.dart';
import 'moze_product_components.dart';
import 'moze_product_motion.dart';
import 'package:material_ui/material_ui.dart';
import '../moze_selectable_text.dart';
import '../core/moze_diagnostics_log.dart';

export 'task_run_summary.dart';

typedef _Event = Map<String, Object?>;

// Identity of a task snapshot, not a file capability. Include the target
// incarnation: the same workspace may be served again after a restart.
typedef _Scope = ({
  String origin,
  String workspace,
  String target,
  String bot,
  String thread
});

_Scope? _scope(_Event detail) {
  final from = detail['handoffSource'];
  if (from is! Map) return null;
  final origin = from['origin'],
      workspace = from['workspaceId'],
      target = from['targetId'],
      bot = detail['botId'],
      thread = detail['threadId'];
  if (!const {'host', 'companion', 'local'}.contains(origin) ||
      [workspace, target, bot, thread]
          .any((v) => v is! String || !RegExp(r'^[\w-]{1,160}$').hasMatch(v))) {
    return null;
  }
  return (
    origin: origin as String,
    workspace: workspace as String,
    target: target as String,
    bot: bot as String,
    thread: thread as String
  );
}

Iterable<Map> _events(_Event detail) {
  final list = detail['events'];
  return list is List ? list.whereType<Map>() : const <Map>[];
}

enum _SourceIssue {
  unbound,
  workspaceChanged,
  taskChanged,
  missing,
  ambiguous,
  changed,
  offline
}

// Display references from the current task's filtered event history only.
// A filename is not an identity or a path. Never turn text into a file action.
class _Ref {
  const _Ref(this.name, this.kind, this.sentByUser, this.at, this.message,
      this.ordinal, this._rawName, this.identity);
  final String? identity;
  final int ordinal;
  final String name, kind, message, _rawName;
  // The ordinal is in the filtered event, never a filesystem index.
  bool matches(_Ref other) =>
      message == other.message &&
      ordinal == other.ordinal &&
      identity == other.identity &&
      sentByUser == other.sentByUser &&
      at == other.at &&
      kind == other.kind &&
      _rawName == other._rawName;
  final bool sentByUser;
  final int? at;
  static Iterable<_Ref> from(List<Map> history) sync* {
    final seen = <(String, int)>{};
    for (final row in history.reversed) {
      final files = row['files'], id = row['id'], role = row['role'];
      if (files is! List ||
          id is! String ||
          !RegExp(r'^[\w-]{1,160}$').hasMatch(id) ||
          row['tool'] != null ||
          (role != 'user' && role != 'bot')) {
        continue;
      }
      for (final (i, f) in files.indexed) {
        if (f is! Map ||
            (f.containsKey('fromTool') && f['fromTool'] != false) ||
            !seen.add((id, i))) {
          continue;
        }
        final kind = f['kind'];
        if (kind != 'image' && kind != 'audio' && kind != 'file') continue;
        final raw = f['name'];
        if (raw is! String || raw.trim().isEmpty) continue;
        final name = raw
            .split(RegExp(r'[/\\]'))
            .last
            .replaceAll(
                RegExp(r'[\x00-\x1F\x7F\u202A-\u202E\u2066-\u2069]'), '')
            .trim();
        if (name.isEmpty) continue;
        final at = row['at'];
        yield _Ref(
            name,
            kind as String,
            role == 'user',
            at is int && at > 0 && at <= 8640000000000000 ? at : null,
            id,
            i,
            raw,
            f['ref'] is String ? f['ref'] as String : null);
      }
    }
  }
}

class TaskOutputs extends StatefulWidget {
  const TaskOutputs(
      {super.key,
      required this.detail,
      required this.assistant,
      required this.time,
      required this.reload,
      this.handoffLedger,
      this.handoffFiles,
      this.onViewTransfer,
      this.loadHandoffTargets,
      this.onTransferArtifact});
  final Map<String, Object?> detail;
  final String assistant;
  final String Function(int?) time;
  final Future<Map<String, Object?>> Function() reload;

  /// Optional injected ledger/service for the task artifact transfer link.
  final MozeHandoffLedger? handoffLedger;
  final MozeHandoffFileService? handoffFiles;

  /// Optional host navigation hook. When absent the transfer history sheet is
  /// opened and closing it returns to this task.
  final Future<void> Function(MozeHandoffRecord record)? onViewTransfer;

  /// Optional host hooks for the artifact handoff preview. The action is only
  /// offered when both hooks and a reliable artifact identity are present.
  final Future<List<Map<String, Object?>>> Function()? loadHandoffTargets;
  final Future<void> Function(MozeArtifactHandoffRequest request)?
      onTransferArtifact;

  @override
  State<TaskOutputs> createState() => _TaskOutputsState();
}

class _TaskOutputsState extends State<TaskOutputs> {
  int _limit = 4;
  _Ref? _checking;
  late MozeHandoffLedger _handoffs;

  @override
  void initState() {
    super.initState();
    _bindLedger();
  }

  void _bindLedger() {
    _handoffs = widget.handoffLedger ?? MozeHandoffLedger.instance;
    _handoffs.addListener(_onLedger);
    unawaited(_handoffs.ensureLoaded());
  }

  void _onLedger() {
    if (mounted) setState(() {});
  }

  @override
  void didUpdateWidget(TaskOutputs oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.handoffLedger != widget.handoffLedger) {
      _handoffs.removeListener(_onLedger);
      _bindLedger();
    }
  }

  @override
  void dispose() {
    _handoffs.removeListener(_onLedger);
    super.dispose();
  }

  /// Exact stable artifact reference match only. A same-named file from a
  /// later task has a different or missing reference and never links here.
  MozeHandoffRecord? _linkedTransfer(_Ref ref) {
    final identity = ref.identity;
    if (identity == null || !mozeValidHandoffArtifactRef(identity)) {
      return null;
    }
    final rows = _handoffs.recordsForArtifact(identity);
    if (rows.isEmpty) return null;
    return rows.first;
  }

  Future<void> _viewTransfer(MozeHandoffRecord record) async {
    final hook = widget.onViewTransfer;
    if (hook != null) {
      await hook(record);
      return;
    }
    if (!mounted) return;
    await showMozeHandoffHistory(
      context,
      deviceId: record.deviceId,
      deviceLabel: record.deviceLabel,
      workspace: record.workspace,
      ledger: _handoffs,
      files: widget.handoffFiles,
    );
  }

  String _reason(_SourceIssue issue) => switch (issue) {
        _SourceIssue.unbound => t(
            'Workspace identity unavailable. Check the activity below.',
            '工作区标识缺失，请查看下方执行记录。'),
        _SourceIssue.workspaceChanged =>
          t('Workspace changed. Reopen the task.', '工作区已切换，请重新打开任务。'),
        _SourceIssue.taskChanged =>
          t('Task changed. Reopen the task.', '任务已切换，请重新打开任务。'),
        _SourceIssue.missing => t(
            'Source is outside recent activity. Check the original chat.',
            '近期记录中找不到这条消息，请查看原对话。'),
        _SourceIssue.ambiguous =>
          t('Duplicate message ID. Check the original chat.', '消息编号重复，请查看原对话。'),
        _SourceIssue.changed =>
          t('Attachment changed. Refresh this task.', '附件已变化，请刷新任务。'),
        _SourceIssue.offline =>
          t('Could not verify the source. Try again.', '无法核对来源，请重试。'),
      };

  _SourceIssue? _verify(_Scope pinned, _Ref ref, _Event detail) {
    final next = _scope(detail);
    if (next == null) return _SourceIssue.unbound;
    if (pinned.origin != next.origin ||
        pinned.workspace != next.workspace ||
        pinned.target != next.target) {
      return _SourceIssue.workspaceChanged;
    }
    if (pinned.bot != next.bot || pinned.thread != next.thread) {
      return _SourceIssue.taskChanged;
    }
    final rows = _events(detail).where((e) => e['id'] == ref.message).toList();
    if (rows.isEmpty) return _SourceIssue.missing;
    if (rows.length > 1) return _SourceIssue.ambiguous;
    return _Ref.from(rows).any(ref.matches) ? null : _SourceIssue.changed;
  }

  Future<void> _source(_Scope pinned, _Ref ref) async {
    if (_checking != null) return;
    setState(() => _checking = ref);
    _Event? fresh;
    try {
      fresh = await widget.reload().timeout(const Duration(seconds: 10));
    } catch (e, st) {
          // Do not expose a native transport exception, URL, or path in the UI.
          mozeLog.warn('task_outputs', 'caught exception in task_outputs.Duration', e, st);
        }
    if (!mounted) return;
    setState(() => _checking = null);
    if (ModalRoute.of(context)?.isCurrent != true ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return;
    }
    final issue = _verify(pinned, ref, widget.detail) ??
        (fresh == null ? _SourceIssue.offline : _verify(pinned, ref, fresh));
    if (issue != null || fresh == null) {
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(_reason(issue ?? _SourceIssue.offline))));
      return;
    }
    final row = _events(fresh).singleWhere((e) => e['id'] == ref.message);
    final text = row['text'] is String ? (row['text'] as String).trim() : '';
    final who = ref.sentByUser ? t('You', '你') : widget.assistant;
    final when = widget.time(ref.at);
    final title = t('Source message', '来源消息');
    final label = t('Attachment #${ref.ordinal + 1}', '附件 #${ref.ordinal + 1}');
    final note = ref.identity != null
        ? t('Attachment verified · Source message only.', '已核对附件版本 · 仅显示来源消息。')
        : t('Message excerpt only. This task provides no file ID.',
            '仅展示来源消息摘录，任务未提供文件标识。');
    await showModalBottomSheet<void>(
      context: context,
      sheetAnimationStyle: MozeMotion.sheetStyle(context),
      useSafeArea: true,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheet) {
        final style = Theme.of(sheet).textTheme;
        return SafeArea(
            child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              Expanded(
                  child: Text(title,
                      style: AppTextStyle.title3.of(sheet, emphasized: true))),
              IconButton(
                  onPressed: () => Navigator.pop(sheet),
                  tooltip: MaterialLocalizations.of(sheet).closeButtonTooltip,
                  icon: const Icon(Icons.close)),
            ]),
            Text(
                [who, when, ref.message].where((v) => v.isNotEmpty).join(' · '),
                style: MozeStyle.metadata(sheet)),
            const SizedBox(height: 12),
            if (text.isNotEmpty) MozeSelectableText(text),
            const Divider(height: 24),
            Text(label, style: style.labelMedium),
            MozeSelectableText(ref.name, style: style.titleMedium),
            const SizedBox(height: 8),
            Text(note, style: style.bodySmall),
          ]),
        ));
      },
    );
  }

  bool _inputs = false;
  String t(String en, String zh) =>
      Localizations.localeOf(context).languageCode == 'zh' ? zh : en;

  Future<List<MozeArtifactTarget>> _loadTargets() async {
    final loader = widget.loadHandoffTargets;
    if (loader == null) return const [];
    final rows = await loader().timeout(const Duration(seconds: 8));
    return rows
        .map(MozeArtifactTarget.fromMap)
        .whereType<MozeArtifactTarget>()
        .toList(growable: false);
  }

  Future<void> _handoffArtifact(_Ref ref, _Scope? scope) async {
    final identity = ref.identity;
    final loader = widget.loadHandoffTargets;
    final transfer = widget.onTransferArtifact;
    if (scope == null ||
        identity == null ||
        !mozeValidHandoffArtifactRef(identity) ||
        loader == null ||
        transfer == null) {
      return;
    }
    final sourceIssue = _verify(scope, ref, widget.detail);
    if (sourceIssue != null) {
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(_reason(sourceIssue))));
      return;
    }
    List<MozeArtifactTarget> targets;
    try {
      targets = await _loadTargets();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(t('Could not read paired devices. Try again.',
                '暂时无法读取已配对设备，请重试。'))));
      }
      return;
    }
    if (!mounted) return;
    if (targets.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(t('No paired target device is available.',
              '当前没有可用的目标设备。'))));
      return;
    }
    final planner = const MozeTaskArtifactHandoffPlanner();
    final source = MozeArtifactSource(
      name: ref.name,
      artifactRef: identity,
      size: null,
      verified: true,
    );
    final request = await showDialog<MozeArtifactHandoffRequest>(
      context: context,
      builder: (dialogContext) => _ArtifactHandoffDialog(
        source: source,
        initialTargets: targets,
        planner: planner,
        loadTargets: _loadTargets,
        text: (en, zh) => t(en, zh),
      ),
    );
    if (!mounted || request == null) return;
    try {
      await transfer(request);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(t(
                'The handoff was not confirmed. Nothing was resent.',
                '交接未得到确认，没有自动重发。'))));
      }
    }
  }

  Widget _transferLink(BuildContext context, _Ref ref, MozeHandoffRecord record) {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    final style = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final labelStyle = style.labelMedium;
    final bodyStyle = style.bodySmall;
    final sourceTask = record.sourceTask ?? t('Not recorded', '未记录');
    final sourceDevice = record.sourceDevice ?? t('Not recorded', '未记录');
    final verified = widget.time(record.verifiedAtMs ?? record.atMs);
    final endpoint = record.direction.targetLabel(zh);
    final status = record.result.label(zh);
    return Container(
      key: ValueKey('task-artifact-link-${ref.message}-${ref.ordinal}'),
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(t('Linked transfer record', '已关联传输记录'),
              style: labelStyle),
          const SizedBox(height: 4),
          Text('${t('Source task', '来源任务')} · $sourceTask',
              style: bodyStyle),
          Text('${t('From device', '生成设备')} · $sourceDevice',
              style: bodyStyle),
          Text('${t('Last verified', '最后核对')} · $verified',
              style: bodyStyle),
          Text('${t('Owning endpoint', '保存端')} · $endpoint · $status',
              style: bodyStyle),
          const SizedBox(height: 4),
          TextButton.icon(
            key: ValueKey('task-artifact-view-transfer-${ref.message}-${ref.ordinal}'),
            onPressed: () => unawaited(_viewTransfer(record)),
            icon: const Icon(Icons.swap_horiz_rounded, size: 18),
            label: Text(t('View transfer result', '查看传输结果')),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final all = _Ref.from(_events(widget.detail).toList()).toList();
    final scope = _scope(widget.detail);
    if (all.isEmpty) return const SizedBox.shrink();
    final uploads = all.where((e) => e.sentByUser).length;
    final outputs = all.length - uploads;
    final inputs = outputs == 0 || (uploads != 0 && _inputs);
    final shown = all.where((e) => e.sentByUser == inputs).toList();
    final names = <String, int>{};
    for (final ref in shown) {
      names.update(ref.name, (n) => n + 1, ifAbsent: () => 1);
    }
    final workspace = switch (scope?.origin) {
      'companion' => t('Connected workspace', '已连接的工作区'),
      'host' => t('Host workspace', '主机工作区'),
      'local' => t('Local workspace', '本机工作区'),
      _ => null,
    };
    final style = Theme.of(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      MozeStyle.divider(context),
      Wrap(spacing: 8, runSpacing: 4, children: [
        for (final user in [false, true])
          if ((user ? uploads : outputs) > 0)
            ChoiceChip(
              showCheckmark: false,
              selected: inputs == user,
              label: Text(user
                  ? t('Inputs · $uploads', '上传文件 · $uploads')
                  : t('Outputs · $outputs', '任务产物 · $outputs')),
              onSelected: (_) => setState(() {
                _inputs = user;
                _limit = 4;
              }),
            ),
      ]),
      if (workspace != null)
        Text(workspace, style: MozeStyle.metadata(context)),
      for (final ref in shown.take(_limit))
        Builder(builder: (context) {
          final linked = inputs ? null : _linkedTransfer(ref);
          return Card(
          key: ValueKey((scope, ref.message, ref.ordinal)),
          margin: const EdgeInsets.only(top: 8),
          elevation: 0,
          shape: AppShape.md,
          color: context.raisedSurfaceLevel.colorOf(style.colorScheme),
          child: PageStorage(
            bucket: PageStorageBucket(),
            child: ExpansionTile(
            shape: AppShape.md,
            collapsedShape: AppShape.md,
            expansionAnimationStyle: MozeMotion.style(context),
            tilePadding: const EdgeInsets.symmetric(horizontal: 12),
            leading: AppIcon(switch (ref.kind) {
              'image' => Icons.image_outlined,
              'audio' => Icons.audiotrack_outlined,
              _ => Icons.insert_drive_file_outlined,
            }),
            title: Text(ref.name,
                style: AppTextStyle.subheadline.of(context, emphasized: true),
                maxLines: 2,
                overflow: TextOverflow.ellipsis),
            subtitle: Text(
                [
                  if (inputs)
                    t('You', '你')
                  else if (widget.assistant.isNotEmpty)
                    widget.assistant,
                  widget.time(ref.at),
                  if (names[ref.name]! > 1)
                    t('Same name ×${names[ref.name]}',
                        '同名 ×${names[ref.name]}'),
                ].where((s) => s.isNotEmpty).join(' · '),
                style: MozeStyle.metadata(context),
                maxLines: 2,
                overflow: TextOverflow.ellipsis),
            childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
            expandedCrossAxisAlignment: CrossAxisAlignment.start,
            children: [
              MozeSelectableText(ref.name),
              MozeSelectableText(
                  t('Source message · ${ref.message} #${ref.ordinal + 1}',
                      '来源消息 · ${ref.message} #${ref.ordinal + 1}'),
                  style: style.textTheme.bodySmall),
              if (scope == null)
                Text(_reason(_SourceIssue.unbound),
                    style: style.textTheme.bodySmall)
              else
                TextButton.icon(
                    onPressed:
                        _checking == null ? () => _source(scope, ref) : null,
                    icon: const Icon(Icons.chat_bubble_outline, size: 18),
                    label: Text(_checking?.matches(ref) == true
                        ? t('Checking…', '正在核对…')
                        : t('View source message', '查看来源消息'))),
              if (!inputs && linked != null)
                _transferLink(context, ref, linked),
              if (!inputs &&
                  widget.loadHandoffTargets != null &&
                  widget.onTransferArtifact != null &&
                  ref.identity != null &&
                  mozeValidHandoffArtifactRef(ref.identity))
                TextButton.icon(
                  key: ValueKey(
                      'task-artifact-transfer-${ref.message}-${ref.ordinal}'),
                  onPressed:
                      _checking == null ? () => unawaited(_handoffArtifact(ref, scope)) : null,
                  icon: const AppIcon(Icons.send_to_mobile_outlined, size: 18),
                  label: Text(t('Hand over to device…', '交接到指定设备…')),
                ),
              if (scope != null)
                TextButton.icon(
                  onPressed: () async {
                    await MozeContextFolderStore.shared.ensureLoaded(scope.workspace);
                    var folder = MozeContextFolderStore.shared
                        .activeFolderFor(scope.workspace);
                    folder ??= MozeContextFolderStore.shared.createFolder(
                      scope.workspace,
                      t('Selected materials', '资料夹'),
                    );
                    MozeContextFolderStore.shared.addItem(
                      workspace: scope.workspace,
                      folderId: folder.id,
                      kind: MozeContextItemKind.artifact,
                      title: ref.name,
                      content: ref.name,
                      fileName: ref.name,
                      source: MozeSourceRef(
                        workspace: scope.workspace,
                        botId: scope.bot.isEmpty ? null : scope.bot,
                        threadId: scope.thread.isEmpty ? null : scope.thread,
                        messageId: ref.message,
                        displayFileName: ref.name,
                      ),
                    );
                    if (context.mounted) {
                      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                        SnackBar(
                          content: Text(
                            t('Saved artifact to folder', '已将产物收进资料夹'),
                          ),
                        ),
                      );
                    }
                  },
                  icon: const Icon(Icons.folder_copy_outlined, size: 18),
                  label: Text(t('Save to folder', '收进资料夹')),
                ),
            ],
          ),
          ),
          );
        }),
      if (shown.length > _limit)
        TextButton(
            onPressed: () => setState(() => _limit += 8),
            child: Text(t('More · ${shown.length - _limit}',
                '更多 · ${shown.length - _limit}'))),
    ]);
  }
}

class _ArtifactHandoffDialog extends StatefulWidget {
  const _ArtifactHandoffDialog({
    required this.source,
    required this.initialTargets,
    required this.planner,
    required this.loadTargets,
    required this.text,
  });

  final MozeArtifactSource source;
  final List<MozeArtifactTarget> initialTargets;
  final MozeTaskArtifactHandoffPlanner planner;
  final Future<List<MozeArtifactTarget>> Function() loadTargets;
  final String Function(String en, String zh) text;

  @override
  State<_ArtifactHandoffDialog> createState() => _ArtifactHandoffDialogState();
}

class _ArtifactHandoffDialogState extends State<_ArtifactHandoffDialog> {
  String? _selectedId;
  late List<MozeArtifactTarget> _targets;
  MozeArtifactHandoffBlock _block = MozeArtifactHandoffBlock.noTargetSelected;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _targets = widget.initialTargets;
  }

  MozeArtifactHandoffPreview get _preview {
    final matches =
        _targets.where((target) => target.id == _selectedId).toList();
    return widget.planner.preview(
      source: widget.source,
      target: matches.length == 1 ? matches.single : null,
    );
  }

  void _select(MozeArtifactTarget target) {
    if (_busy) return;
    setState(() {
      _selectedId = target.id;
      _block = widget.planner
          .preview(source: widget.source, target: target)
          .block;
    });
  }

  Future<void> _submit() async {
    final preview = _preview;
    if (!preview.canSubmit || _busy) return;
    setState(() => _busy = true);
    List<MozeArtifactTarget> fresh;
    try {
      fresh = await widget.loadTargets();
    } catch (_) {
      if (mounted) {
        setState(() {
          _busy = false;
          _block = MozeArtifactHandoffBlock.targetChanged;
        });
      }
      return;
    }
    if (!mounted) return;
    final block =
        widget.planner.validateForSubmit(preview, freshTargets: fresh);
    if (block != MozeArtifactHandoffBlock.none) {
      setState(() {
        _busy = false;
        _block = block;
      });
      return;
    }
    final request = widget.planner.request(preview);
    if (request == null) {
      setState(() => _busy = false);
      return;
    }
    Navigator.pop(context, request);
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.text;
    final zh = t('en', 'zh') == 'zh';
    final preview = _preview;
    final scheme = Theme.of(context).colorScheme;
    final block = _block == MozeArtifactHandoffBlock.none
        ? preview.block
        : _block;
    return AlertDialog(
      key: const ValueKey('artifact-handoff-dialog'),
      scrollable: true,
      title: Text(t('Hand over task artifact', '交接任务产物')),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            t('Choose a target explicitly. The device is checked again before submit.',
                '请明确选择目标设备；提交前会再次核对设备状态。'),
            style: MozeStyle.metadata(context),
          ),
          const SizedBox(height: 8),
          for (final target in _targets)
            ListTile(
              key: ValueKey('artifact-target-${target.id}'),
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(
                target.id == _selectedId
                    ? Icons.radio_button_checked
                    : Icons.radio_button_unchecked,
                size: 20,
              ),
              title: Text(target.label, maxLines: 2, overflow: TextOverflow.ellipsis),
              subtitle: Text(
                !target.paired || target.revoked
                    ? t('Revoked', '已撤销')
                    : !target.online
                        ? t('Offline', '离线')
                        : !target.fileAllowed
                            ? t('File transfer not allowed', '未授权文件传输')
                            : t('Available', '可用'),
                style: MozeStyle.metadata(context),
              ),
              selected: target.id == _selectedId,
              onTap: _busy ? null : () => _select(target),
            ),
          const Divider(height: 20),
          _previewRow(context, 'artifact-handoff-source',
              t('Source file', '源文件'), widget.source.name),
          _previewRow(context, 'artifact-handoff-target',
              t('Target device', '目标设备'), preview.targetLabel.isEmpty
                  ? t('Not selected', '未选择')
                  : preview.targetLabel),
          _previewRow(context, 'artifact-handoff-direction',
              t('Direction', '方向'), zh ? '手机 → Mac' : 'Phone → Mac'),
          _previewRow(context, 'artifact-handoff-size',
              t('Size', '大小'),
              widget.source.size == null
                  ? t('To be read from the source', '待从源文件读取')
                  : '${widget.source.size} B'),
          if (block != MozeArtifactHandoffBlock.none)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                widget.planner.blockMessage(block, zh),
                key: const ValueKey('artifact-handoff-block'),
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: scheme.error,
                    ),
              ),
            ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context),
          child: Text(t('Cancel', '取消')),
        ),
        FilledButton(
          key: const ValueKey('artifact-handoff-confirm'),
          onPressed: !_busy && preview.canSubmit && block == MozeArtifactHandoffBlock.none
              ? () => unawaited(_submit())
              : null,
          child: Text(_busy
              ? t('Checking target…', '正在核对目标…')
              : t('Confirm handoff', '确认交接')),
        ),
      ],
    );
  }

  Widget _previewRow(
      BuildContext context, String key, String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 86, child: Text(label, style: MozeStyle.metadata(context))),
          Expanded(child: Text(value, key: ValueKey(key))),
        ],
      ),
    );
  }
}
