import 'package:fl_clash/ui/typography.dart';
import '../app_icon.dart';
import 'moze_product_components.dart';
import 'moze_product_motion.dart';
import 'package:material_ui/material_ui.dart';

/// Watched completions are independent of chat unread markers and approvals.
/// Neither opening the sheet nor viewing a task acknowledges a receipt.
class TaskNoticesButton extends StatelessWidget {
  const TaskNoticesButton(
      {super.key,
      required this.notices,
      required this.tasks,
      required this.time,
      required this.open,
      this.exactTurn = false,
      required this.markRead});
  final bool exactTurn;
  final List<Map<String, Object?>>? notices;
  final List<Map<String, Object?>> tasks;
  final String Function(int) time;
  final Future<void> Function(Map<String, Object?> task) open;
  final Future<void> Function(Map<String, String> scope) markRead;

  @override
  Widget build(BuildContext context) {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    if (notices == null) {
      return Text(zh ? '任务通知暂不可用' : 'Task updates unavailable',
          style: MozeStyle.metadata(context));
    }
    final allowed = {
      for (final task in tasks) (task['botId'], task['threadId']): task
    };
    final items = <_Notice>[];
    final seen = <String>{};
    for (final n in notices!) {
      final bot = n['botId'],
          thread = n['threadId'],
          id = n['id'],
          at = n['at'],
          success = n['success'];
      final task = allowed[(bot, thread)];
      if (task == null ||
          bot is! String ||
          thread is! String ||
          id is! String ||
          !RegExp(r'^[0-9a-f]{64}$').hasMatch(id) ||
          at is! int ||
          at <= 0 ||
          at > 8640000000000000 ||
          success is! bool ||
          n['read'] == true ||
          !seen.add(id)) {
        continue;
      }
      items.add((
        task: task,
        scope: {'botId': bot, 'threadId': thread, 'id': id},
        time: time(at),
        success: success
      ));
    }
    if (items.isEmpty) return const SizedBox.shrink();
    return TextButton.icon(
        icon: const Icon(Icons.notifications_none, size: 18),
        label: Text(
            zh ? '任务更新 · ${items.length}' : 'Task updates · ${items.length}'),
        onPressed: () async {
          final chosen = await showModalBottomSheet<_Notice>(
              context: context,
              sheetAnimationStyle: MozeMotion.sheetStyle(context),
              showDragHandle: true,
              useSafeArea: true,
              isScrollControlled: true,
              builder: (_) => _Updates(items: items, markRead: markRead));
          if (chosen != null && context.mounted)
            await open({
              ...chosen.task,
              if (exactTurn) 'noticeId': chosen.scope['id'],
              'fromNotice': true
            });
        });
  }
}

typedef _Notice = ({
  Map<String, Object?> task,
  Map<String, String> scope,
  String time,
  bool success
});

class _Updates extends StatefulWidget {
  const _Updates({required this.items, required this.markRead});
  final List<_Notice> items;
  final Future<void> Function(Map<String, String>) markRead;
  @override
  State<_Updates> createState() => _UpdatesState();
}

class _UpdatesState extends State<_Updates> {
  late final _items = List<_Notice>.of(widget.items);
  String? _writing, _failed;

  Future<void> _read(_Notice entry) async {
    if (_writing != null) return;
    setState(() {
      _writing = entry.scope['id'];
      _failed = null;
    });
    try {
      await widget.markRead(entry.scope);
      if (!mounted) return;
      setState(() {
        _items.remove(entry);
        _writing = null;
      });
      if (_items.isEmpty) Navigator.pop(context);
    } catch (_) {
      if (mounted) {
        setState(() {
          _failed = entry.scope['id'];
          _writing = null;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final zh = Localizations.localeOf(context).languageCode == 'zh';
    return SafeArea(
        top: false,
        child: FractionallySizedBox(
            heightFactor: 0.72,
            child: Column(children: [
              Semantics(
                header: true,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: Text(zh ? '关注的任务' : 'Watched tasks',
                      style: AppTextStyle.title3.of(context, emphasized: true)),
                ),
              ),
              Expanded(
                  child: ListView.separated(
                      itemCount: _items.length,
                      separatorBuilder: (context, _) =>
                          MozeStyle.divider(context, indent: 56),
                      itemBuilder: (_, index) {
                        final item = _items[index];
                        final id = item.scope['id'];
                        final status = item.success
                            ? (zh ? '本轮已结束' : 'Turn finished')
                            : (zh ? '本轮失败' : 'Turn failed');
                        return ListTile(
                          key: ValueKey('${item.scope['id'] ?? ''}'),
                          titleTextStyle: MozeStyle.title(context),
                          subtitleTextStyle: _failed == id
                              ? MozeStyle.metadata(context).copyWith(
                                  color: Theme.of(context).colorScheme.error)
                              : MozeStyle.metadata(context),
                          leading: AppIcon(
                              item.success
                                  ? Icons.task_alt
                                  : Icons.error_outline,
                              size: MozeStyle.iconSize,
                              color: item.success
                                  ? Theme.of(context).colorScheme.primary
                                  : Theme.of(context).colorScheme.error),
                          title: Text('${item.task["title"] ?? ""}',
                              maxLines: 2, overflow: TextOverflow.ellipsis),
                          subtitle: Text([
                            [status, item.time, item.task['botName']]
                                .whereType<String>()
                                .where((e) => e.isNotEmpty)
                                .join(' · '),
                            if (_failed == id)
                              zh
                                  ? '标记失败，请重试。'
                                  : 'Could not mark as read. Try again.',
                          ].join('\n')),
                          onTap: _writing == null
                              ? () => Navigator.pop(context, item)
                              : null,
                          trailing: _writing == id
                              ? const SizedBox.square(
                                  dimension: 22,
                                  child:
                                      CircularProgressIndicator(strokeWidth: 2))
                              : IconButton(
                                  tooltip: zh ? '标为已读' : 'Mark as read',
                                  onPressed: _writing == null
                                      ? () => _read(item)
                                      : null,
                                  icon: const AppIcon(Icons.done)),
                        );
                      })),
            ])));
  }
}
