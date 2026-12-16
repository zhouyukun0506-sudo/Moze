part of '../main.dart';

typedef _TaskId = (Object?, Object?);
_TaskId _taskId(_WorkRow row) => (row['botId'], row['threadId']);

/// Retain the host's Material predictive-back gesture (including ColorOS).
class _WorkbenchRoute<T> extends MaterialPageRoute<T> {
  _WorkbenchRoute({required this.reduceMotion, required super.builder});
  final bool reduceMotion;
  @override
  Duration get transitionDuration =>
      reduceMotion ? Duration.zero : super.transitionDuration;
  @override
  Duration get reverseTransitionDuration =>
      reduceMotion ? Duration.zero : super.reverseTransitionDuration;
}

class _TaskProblem extends StatelessWidget {
  const _TaskProblem({required this.message, required this.retry});
  final String message;
  final VoidCallback retry;
  @override
  Widget build(BuildContext context) => Semantics(
        liveRegion: true,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Row(children: [
            Expanded(
                child: Text(message,
                    style:
                        TextStyle(color: Theme.of(context).colorScheme.error))),
            TextButton(
                onPressed: retry, child: Text(_text(context, 'Retry', '重试'))),
          ]),
        ),
      );
}

class _TaskTile extends StatelessWidget {
  const _TaskTile({
    required super.key,
    required this.row,
    required this.selected,
    required this.open,
    required this.move,
  });
  final _WorkRow row;
  final bool selected;
  final VoidCallback open, move;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final mac = theme.platform == TargetPlatform.macOS;
    final large = MediaQuery.textScalerOf(context).scale(14) > 19;
    final status = row['status'];
    final start = row['started'];
    final seconds = status == 'running' && start is num && start > 0
        ? (DateTime.now().millisecondsSinceEpoch - start.toInt()) ~/ 1000
        : 0;
    final elapsed = seconds > 0 ? '${seconds ~/ 60}m ${seconds % 60}s' : '';
    final updated = _workTime(context, row['updated']);
    final caption = MozeStyle.time(context);
    // Short local times stay flush with the trailing edge. Use a separate
    // line for full dates instead of losing the task title to the timestamp.
    final stackTime = large || updated.length > 10;
    final tone = switch (status) {
      'failed' || 'interrupted' => MozeTone.error,
      'waiting' || 'parked' => MozeTone.attention,
      'running' => MozeTone.active,
      _ => MozeTone.neutral,
    };
    final metadata = [elapsed, row['botName'], row['step'] ?? row['model']]
        .whereType<String>()
        .where((s) => s.isNotEmpty)
        .join(' · ');
    final tile = Semantics(
      selected: selected,
      button: true,
      child: ElasticPress(
        scale: .992,
        child: InkWell(
          key: ValueKey('work-${row['threadId']}'),
          onTap: open,
          onLongPress: move,
          onSecondaryTap: mac ? move : null,
          hoverColor: scheme.onSurface.withValues(alpha: .05),
          focusColor: scheme.primary.withValues(alpha: .13),
          child: Padding(
            padding:
                EdgeInsets.symmetric(horizontal: 12, vertical: mac ? 10 : 12),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: ExcludeSemantics(
                    child: IconTheme(
                  data: const IconThemeData(size: MozeStyle.iconSize),
                  child: _WorkMark(status),
                )),
              ),
              const SizedBox(width: 10),
              Expanded(
                  child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(children: [
                    Expanded(
                        child: Text(_localizeThreadTitle(context, row['title']),
                            maxLines: large ? 3 : 1,
                            overflow: TextOverflow.ellipsis,
                            style: mac
                                ? AppTextStyle.callout
                                    .of(context, emphasized: true)
                                : MozeStyle.title(context))),
                    if (!stackTime && updated.isNotEmpty) ...[
                      const SizedBox(width: 8),
                      Text(updated, style: caption),
                    ],
                  ]),
                  const SizedBox(height: 4),
                  MozeStatusLabel(
                    _stateName(context, status),
                    tone: tone,
                    detail: metadata,
                    maxLines: large ? 3 : 2,
                  ),
                  if (stackTime && updated.isNotEmpty)
                    Text(updated,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: caption),
                ],
              )),
            ]),
          ),
        ),
      ),
    );
    if (!mac) return tile;
    return Focus(
      canRequestFocus: false,
      onKeyEvent: (node, event) {
        if (event is KeyUpEvent) return KeyEventResult.ignored;
        final direction = switch (event.logicalKey) {
          LogicalKeyboardKey.arrowUp => TraversalDirection.up,
          LogicalKeyboardKey.arrowDown => TraversalDirection.down,
          _ => null,
        };
        if (direction == null) return KeyEventResult.ignored;
        return FocusManager.instance.primaryFocus
                    ?.focusInDirection(direction) ==
                true
            ? KeyEventResult.handled
            : KeyEventResult.ignored;
      },
      child: tile,
    );
  }
}
