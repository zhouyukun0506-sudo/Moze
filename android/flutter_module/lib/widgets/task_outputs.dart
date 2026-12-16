import 'package:fl_clash/ui/shape.dart';
import 'package:fl_clash/ui/surface.dart';
import 'package:fl_clash/ui/typography.dart';
import '../app_icon.dart';
import 'moze_product_components.dart';
import 'moze_product_motion.dart';
import 'package:material_ui/material_ui.dart';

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
      required this.reload});
  final Map<String, Object?> detail;
  final String assistant;
  final String Function(int?) time;
  final Future<Map<String, Object?>> Function() reload;

  @override
  State<TaskOutputs> createState() => _TaskOutputsState();
}

class _TaskOutputsState extends State<TaskOutputs> {
  int _limit = 4;
  _Ref? _checking;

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
    } catch (_) {
      // Do not expose a native transport exception, URL, or path in the UI.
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
      sheetAnimationStyle: MozeMotion.style(context),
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
            if (text.isNotEmpty) SelectableText(text),
            const Divider(height: 24),
            Text(label, style: style.labelMedium),
            SelectableText(ref.name, style: style.titleMedium),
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
        Card(
          key: ValueKey((scope, ref.message, ref.ordinal)),
          margin: const EdgeInsets.only(top: 8),
          elevation: 0,
          shape: AppShape.md,
          color: context.raisedSurfaceLevel.colorOf(style.colorScheme),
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
              SelectableText(ref.name),
              SelectableText(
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
            ],
          ),
        ),
      if (shown.length > _limit)
        TextButton(
            onPressed: () => setState(() => _limit += 8),
            child: Text(t('More · ${shown.length - _limit}',
                '更多 · ${shown.length - _limit}'))),
    ]);
  }
}
