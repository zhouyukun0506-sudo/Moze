part of 'paired_phone_workspace.dart';

/// Only the phone's display projection crosses this boundary. An unknown
/// field (including a provider's internal trace or tool arguments) invalidates
/// the entire frame, rather than leaving it in a generic payload or log.
String _phoneDigest(Object? value) =>
    value is String && _digestPattern.hasMatch(value) ? value : _invalid();

typedef _PhoneTool = ({String id, String name, String status});

class _PhoneProgress {
  const _PhoneProgress({
    required this.cursor,
    required this.revision,
    required this.busy,
    required this.run,
    required this.message,
    required this.summary,
    required this.elapsedMs,
    required this.tools,
    required this.text,
  });
  final String cursor, revision, run, message, summary, text;
  final bool busy;
  final int elapsedMs;
  final List<_PhoneTool> tools;

  static _PhoneProgress read(_Body data, _PhoneProgress? before) {
    final m = _map(data, {
      'cursor',
      'revision',
      'changed',
      'busy',
      'runId',
      'messageId',
      'thinking',
      'elapsedMs',
      'tools',
      'text',
      'append',
      'baseCursor',
    });
    final cursor = _phoneDigest(m['cursor']);
    final revision = _phoneDigest(m['revision']);
    final changed = m['changed'], busy = m['busy'], ms = m['elapsedMs'];
    final run = m['runId'] == '' ? '' : _phoneDigest(m['runId']);
    final id = m['messageId'] == '' ? '' : _relayId(m['messageId']);
    final appending = m['append'] == true;
    if (busy is! bool ||
        changed is! bool ||
        changed != (cursor != before?.cursor) ||
        ms is! int ||
        ms < 0 ||
        ms > 2592000000 ||
        (m.containsKey('append') && !appending) ||
        appending != m.containsKey('baseCursor')) {
      _invalid();
    }
    final tools =
        _rows<_PhoneTool>(m['tools'], {'id', 'name', 'status'}, (row, toolId) {
      final name = _plain(row['name'], 256);
      final status = row['status'];
      if (name.trim().isEmpty ||
          name.length > 64 ||
          _unsafe.hasMatch(name) ||
          (status != 'running' && status != 'done' && status != 'error')) {
        _invalid();
      }
      return (id: toolId, name: name, status: status as String);
    }, limit: 8);
    var summary = _plain(m['thinking'], 8192);
    var text = _plain(m['text'], 131072);
    if (appending) {
      if (before == null ||
          !changed ||
          before.cursor != _phoneDigest(m['baseCursor']) ||
          !before.busy ||
          run.isEmpty ||
          before.run != run ||
          (before.message.isNotEmpty && before.message != id)) {
        _invalid();
      }
      // A delta only applies to this exact in-memory projection. A rebind
      // starts with an empty cursor; it cannot accidentally join two runs.
      summary = _plain(before.summary + summary, 8192);
      text = _plain(before.text + text, 131072);
    }
    if (!changed) {
      if (before == null ||
          summary.isNotEmpty ||
          text.isNotEmpty ||
          tools.isNotEmpty ||
          before.busy != busy ||
          run != before.run ||
          before.message != id) {
        _invalid();
      }
      summary = before.summary;
      text = before.text;
    }
    return _PhoneProgress(
      cursor: cursor,
      revision: revision,
      busy: busy,
      run: run,
      message: id,
      elapsedMs: ms,
      summary: summary,
      text: text,
      tools: changed ? tools : before!.tools,
    );
  }
}

// Translate only the phone's closed vocabulary. Never translate arbitrary
// assistant text, tool arguments, or unrecognized event payloads.
const _toolLabels = <String, String>{
  '检索': 'Search', '浏览网页': 'Browsing', '读取文件': 'Read file',
  '执行命令': 'Run command', '编辑文件': 'Edit file', '写入文件': 'Write file',
  '生成图片': 'Generate image', '计算': 'Calculate', '调用工具': 'Tool',
};

String _phonePhase(String line) {
  const phases = <String, String>{
    '手机正在处理': 'Processing on phone',
    '正在等待可用资源': 'Waiting for resources',
    '等待手机确认': 'Waiting for phone approval',
    '正在重试': 'Retrying', '继续处理': 'Resuming',
    '正在思考': 'Thinking', '正在生成回复': 'Generating reply',
  };
  if (phases.containsKey(line)) return phases[line]!;
  for (final entry in _toolLabels.entries) {
    if (line == '正在${entry.key}') return '${entry.value} · Running';
    if (line == '${entry.key}完成') return '${entry.value} · Done';
    if (line == '${entry.key}失败') return '${entry.value} · Failed';
  }
  return line;
}

/// One rebuild island for the live suffix. Neither editor selection, ITUI
/// state in the history, nor the rest of the window depends on token arrival.
class _InlineRun extends StatelessWidget {
  const _InlineRun({required this.progress, required super.key});
  final ValueNotifier<_PhoneProgress?> progress;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<_PhoneProgress?>(
        valueListenable: progress,
        builder: (context, current, _) {
          if (current == null || !current.busy) return const SizedBox.shrink();
          return Column(
            key: ValueKey(('inline-live-run', current.run)),
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _InlineRunStatus(current: current),
              if (current.text.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: MozeStyle.gap),
                  child: MozePairedMessageContent(
                    key: const ValueKey('inline-progress-body'),
                    messageId: current.message.isEmpty
                        ? 'live_${current.run}'
                        : current.message,
                    own: false,
                    text: current.text,
                  ),
                ),
            ],
          );
        },
      );
}

class _InlineRunStatus extends StatefulWidget {
  const _InlineRunStatus({required this.current});
  final _PhoneProgress current;
  @override
  State<_InlineRunStatus> createState() => _InlineRunStatusState();
}

class _InlineRunStatusState extends State<_InlineRunStatus> {
  final _scroll = ScrollController(keepScrollOffset: false);
  bool _expanded = true;
  void _follow() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients || !_expanded) return;
      _scroll.jumpTo(_scroll.position.maxScrollExtent);
    });
  }

  @override
  void initState() {
    super.initState();
    _follow();
  }

  @override
  void didUpdateWidget(_InlineRunStatus old) {
    super.didUpdateWidget(old);
    if (widget.current.summary != old.current.summary &&
        (!_scroll.hasClients || _scroll.position.extentAfter < 18)) {
      _follow();
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final current = widget.current;
    final colors = Theme.of(context).colorScheme;
    final reduced = MediaQuery.disableAnimationsOf(context);
    String t(String en, String zh) => mozeT(context, en, zh);
    final summary = current.summary;
    final hasSummary = summary.trim().isNotEmpty;
    final waiting = current.text.isEmpty &&
        !current.tools.any((tool) => tool.status == 'running');
    final label = hasSummary
        ? t('Thinking summary', '思考摘要')
        : waiting
            ? t('Thinking', '正在思考')
            : t('In progress', '正在生成');
    final details = hasSummary && _expanded
        ? Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(
                MozeStyle.inset, 0, MozeStyle.inset, MozeStyle.inset),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 128),
              child: SingleChildScrollView(
                key: const ValueKey('inline-progress-scroll'),
                primary: false,
                controller: _scroll,
                child: Text(
                  t(summary.split('\n').map(_phonePhase).join('\n'), summary),
                  key: const ValueKey('inline-progress-summary'),
                  style: AppTextStyle.footnote
                      .of(context)
                      .copyWith(color: colors.onSurfaceVariant),
                ),
              ),
            ),
          )
        : const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Material(
            color: SurfaceLevel.card.colorOf(colors),
            shape: AppShape.md,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // The disclosure controls are not part of the answer text.
                // A click inside SelectionArea must not highlight the clock.
                SelectionContainer.disabled(
                    child: Semantics(
                  expanded: hasSummary ? _expanded : null,
                  child: InkWell(
                    key: const ValueKey('inline-progress-toggle'),
                    customBorder: AppShape.md,
                    onTap: !hasSummary
                        ? null
                        : () {
                            setState(() => _expanded = !_expanded);
                            if (_expanded) _follow();
                          },
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                          minHeight: MozeStyle.desktopTarget),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: MozeStyle.inset, vertical: 6),
                        child: Row(children: [
                          AppIcon(Icons.psychology_outlined,
                              size: 18, color: colors.primary),
                          const SizedBox(width: MozeStyle.gap),
                          Expanded(
                              child: Text(label,
                                  style: AppTextStyle.footnote
                                      .of(context, emphasized: true))),
                          const SizedBox(width: 6),
                          _RunClock(base: current.elapsedMs),
                          if (hasSummary) ...[
                            const SizedBox(width: 6),
                            AnimatedRotation(
                              turns: _expanded ? .5 : 0,
                              duration:
                                  reduced ? Duration.zero : MozeMotion.enter,
                              curve: Curves.easeOutCubic,
                              child: AppIcon(Icons.expand_more,
                                  size: 18, color: colors.onSurfaceVariant),
                            ),
                          ],
                        ]),
                      ),
                    ),
                  ),
                )),
                if (reduced)
                  details
                else
                  AnimatedSize(
                      alignment: Alignment.topCenter,
                      duration: MozeMotion.enter,
                      reverseDuration: MozeMotion.exit,
                      curve: Curves.easeOutCubic,
                      child: details),
              ],
            ),
          ),
          if (current.tools.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: MozeStyle.gap),
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final tool in current.tools)
                    _RunTool(key: ValueKey(tool.id), tool: tool),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// Keep elapsed-time changes local to a single text node. Never restart at
/// zero between samples, or run a per-frame timer for elapsed seconds.
class _RunClock extends StatefulWidget {
  const _RunClock({required this.base});
  final int base;
  @override
  State<_RunClock> createState() => _RunClockState();
}

class _RunClockState extends State<_RunClock> {
  late int _seconds = widget.base ~/ 1000;
  late final Timer _tick;
  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && TickerMode.valuesOf(context).enabled) {
        setState(() => _seconds++);
      }
    });
  }

  @override
  void didUpdateWidget(_RunClock old) {
    super.didUpdateWidget(old);
    if (widget.base ~/ 1000 > _seconds) _seconds = widget.base ~/ 1000;
  }

  @override
  void dispose() {
    _tick.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final text = _seconds < 60
        ? mozeT(context, '${_seconds}s', '$_seconds 秒')
        : '${_seconds ~/ 60}:${(_seconds % 60).toString().padLeft(2, '0')}';
    return Text(text,
        key: const ValueKey('inline-progress-elapsed'),
        style: MozeStyle.time(context));
  }
}

class _RunTool extends StatelessWidget {
  const _RunTool({required this.tool, required super.key});
  final _PhoneTool tool;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final name = mozeT(context, _toolLabels[tool.name] ?? 'Tool',
        _toolLabels.containsKey(tool.name) ? tool.name : '调用工具');
    final active = tool.status == 'running';
    final error = tool.status == 'error';
    final tint = error
        ? colors.error
        : active
            ? MozeStyle.color(context, MozeTone.active)
            : colors.onSurfaceVariant;
    final label = mozeT(
        context,
        active
            ? 'Running'
            : error
                ? 'Failed'
                : 'Done',
        active
            ? '执行中'
            : error
                ? '失败'
                : '完成');
    final bg = Color.alphaBlend(
        tint.withValues(alpha: .075), SurfaceLevel.page.colorOf(colors));
    final a = tint.computeLuminance() + .05, b = bg.computeLuminance() + .05;
    final ink = (a > b ? a / b : b / a) >= 4.5 ? tint : colors.onSurface;
    return Semantics(
      label: '$name · $label',
      excludeSemantics: true,
      child: DecoratedBox(
        decoration: ShapeDecoration(color: bg, shape: AppShape.full),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 10),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (active)
                MozePresenceMark(
                    running: true, label: label, compact: false, background: bg)
              else
                AppIcon(error ? Icons.error_outline : Icons.check,
                    size: 14, color: tint),
              const SizedBox(width: 5),
              Flexible(
                child: Text('$name · $label',
                    overflow: TextOverflow.ellipsis,
                    maxLines: 2,
                    style: AppTextStyle.caption1
                        .of(context, emphasized: true)
                        .copyWith(color: ink)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
