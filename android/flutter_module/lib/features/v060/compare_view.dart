import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/moze_bridge.dart';
import '../../core/workspace_viewport.dart';
import '../../moze_selectable_text.dart';
import '../../widgets/moze_product_components.dart';
import 'answer_compare.dart';
import '../v081/delta_panels_801.dart';

Color _compareHairline(BuildContext context) =>
    DividerTheme.of(context).color ??
    Theme.of(context).colorScheme.onSurface.withValues(alpha: .14);

String _candidateShortLabel(MozeCompareCandidate c) {
  final parts = <String>[
    if (c.assistantName.trim().isNotEmpty) c.assistantName.trim(),
    if (c.modelName != null && c.modelName!.trim().isNotEmpty)
      c.modelName!.trim(),
    if (c.threadTitle.trim().isNotEmpty) c.threadTitle.trim(),
  ];
  if (c.timestampMs > 0) {
    final dt = DateTime.fromMillisecondsSinceEpoch(c.timestampMs);
    parts.add(
      '${dt.month}/${dt.day} ${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}',
    );
  }
  return parts.isEmpty ? c.id : parts.join(' · ');
}

/// UI 2: Slim toolbar-height staging bar shown after selecting 1 answer to compare.
class MozeCompareStagingBar extends StatelessWidget {
  const MozeCompareStagingBar({
    super.key,
    required this.staged,
    required this.onClear,
    this.onJumpToStaged,
  });

  final MozeCompareCandidate staged;
  final VoidCallback onClear;
  final VoidCallback? onJumpToStaged;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final short = _candidateShortLabel(staged);
    final label = mozeT(
      context,
      '1 selected ($short) · Pick another',
      '已选 1 条（$short）· 找另一条',
    );
    return Material(
      color: scheme.surfaceContainerHighest.withValues(alpha: 0.72),
      child: Container(
        constraints: BoxConstraints(
          minHeight: MozeStyle.controlTarget(defaultTargetPlatform),
        ),
        padding: const EdgeInsets.symmetric(horizontal: MozeStyle.gutter),
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(color: _compareHairline(context)),
          ),
        ),
        child: Row(
          children: [
            Icon(
              Icons.compare_arrows_rounded,
              size: 18,
              color: MozeStyle.color(context, MozeTone.active),
            ),
            const SizedBox(width: MozeStyle.gap),
            Expanded(
              child: InkWell(
                onTap: onJumpToStaged,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                  ),
                ),
              ),
            ),
            TextButton(
              onPressed: onClear,
              child: Text(mozeT(context, 'Cancel', '取消')),
            ),
          ],
        ),
      ),
    );
  }
}

/// F2 + UI 2 + UI 3: Multi-answer comparison, block alignment, token diff & synthesis view.
class MozeComparePane extends StatefulWidget {
  const MozeComparePane({
    super.key,
    required this.session,
    required this.onClose,
    required this.onJumpToSource,
    this.onCreateEditableDoc,
    this.onSaveToContextFolder,
    this.onPickReplacement,
    this.onAdoptDraft,
    this.onAdoptPartial,
    this.showInternalBackButton = true,
  });

  final MozeCompareSessionState session;
  final VoidCallback onClose;
  final ValueChanged<MozeCompareCandidate> onJumpToSource;
  final Future<void> Function(
    MozeCompareCandidate left,
    MozeCompareCandidate right,
    List<MozeSynthesizedSegment> segments,
  )? onCreateEditableDoc;
  final Future<void> Function(
    String synthesizedMarkdown,
    List<MozeSynthesizedSegment> segments,
  )? onSaveToContextFolder;
  final ValueChanged<bool>? onPickReplacement;

  /// 仅采纳某个方案写入新草案（不自动发送、不改原安排）；为空时不显示字段/段落对照与采纳按钮。
  final void Function(String text)? onAdoptDraft;

  /// 只采纳所选变化项写入 compare-adopt 新草案通道（返回是否真实写入成功）。
  final Future<bool> Function(String newPlanText, String diffSummary)?
      onAdoptPartial;
  final bool showInternalBackButton;

  @override
  State<MozeComparePane> createState() => _MozeComparePaneState();
}

class _MozeComparePaneState extends State<MozeComparePane> {
  final Set<int> _expandedEqualRuns = <int>{};
  final Map<int, GlobalKey> _diffKeys = <int, GlobalKey>{};
  int _activeDiffCursor = 0;
  bool _cancelled = false;
  bool _showSynthesis = false;
  bool _planFieldMode = false;
  final ScrollController _scrollController = ScrollController();

  @override
  void didUpdateWidget(covariant MozeComparePane oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.session != widget.session) {
      _expandedEqualRuns.clear();
      _diffKeys.clear();
      _activeDiffCursor = 0;
    }
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _stepDiff(int delta) {
    final total = widget.session.result.changeCount;
    if (total <= 0) return;
    setState(() {
      _activeDiffCursor = (_activeDiffCursor + delta).clamp(0, total - 1);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = _diffKeys[_activeDiffCursor]?.currentContext;
      if (ctx != null && mounted) {
        final disableAnim = MediaQuery.disableAnimationsOf(ctx);
        Scrollable.ensureVisible(
          ctx,
          alignment: 0.15,
          duration:
              disableAnim ? Duration.zero : const Duration(milliseconds: 180),
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.session;
    final res = s.result;
    final diffCount = res.changeCount;
    final currentIdx =
        diffCount == 0 ? 0 : _activeDiffCursor.clamp(0, diffCount - 1) + 1;
    final width = MediaQuery.sizeOf(context).width;
    final sideBySide = usesMozeDesktop(width);

    return Shortcuts(
      shortcuts: <ShortcutActivator, Intent>{
        const SingleActivator(LogicalKeyboardKey.keyJ):
            const _CompareStepIntent(1),
        const SingleActivator(LogicalKeyboardKey.keyK):
            const _CompareStepIntent(-1),
        const SingleActivator(LogicalKeyboardKey.escape):
            const _CompareCloseIntent(),
        const SingleActivator(LogicalKeyboardKey.arrowDown, alt: true):
            const _CompareStepIntent(1),
        const SingleActivator(LogicalKeyboardKey.arrowUp, alt: true):
            const _CompareStepIntent(-1),
      },
      child: Actions(
        actions: <Type, Action<Intent>>{
          _CompareStepIntent: CallbackAction<_CompareStepIntent>(
            onInvoke: (intent) {
              _stepDiff(intent.delta);
              return null;
            },
          ),
          _CompareCloseIntent: CallbackAction<_CompareCloseIntent>(
            onInvoke: (intent) {
              widget.onClose();
              return null;
            },
          ),
        },
        child: Focus(
          autofocus: true,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildToolbar(context, currentIdx, diffCount),
              _buildCandidateHeaders(context, sideBySide),
              if (widget.onAdoptDraft != null)
                Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: MozeStyle.gutter),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: FilterChip(
                      key: const ValueKey('compare-plan-detail-toggle'),
                      label: Text(mozeT(
                          context, 'Field / passage compare', '方案字段与段落对照')),
                      selected: _planFieldMode,
                      onSelected: (v) => setState(() => _planFieldMode = v),
                    ),
                  ),
                ),
              if (res.cancelled)
                Padding(
                  padding: const EdgeInsets.all(MozeStyle.inset),
                  child: MozeFeedback(
                    kind: MozeFeedbackKind.partial,
                    title: mozeT(
                      context,
                      'Comparison stopped early',
                      '已停止继续比对',
                    ),
                    actionLabel: mozeT(context, 'Resume', '重新比对'),
                    onAction: () => setState(() {
                      _cancelled = false;
                      s.recompute(isCancelled: () => _cancelled);
                    }),
                  ),
                ),
              Expanded(
                child: _planFieldMode && widget.onAdoptDraft != null
                    ? SingleChildScrollView(
                        padding: const EdgeInsets.all(MozeStyle.gutter),
                        child: PlanCompareDetailView(
                          left: s.left.text,
                          right: s.right.text,
                          leftLabel: 'A · ${_candidateShortLabel(s.left)}',
                          rightLabel: 'B · ${_candidateShortLabel(s.right)}',
                          onAdoptToDraft: (text, _) =>
                              widget.onAdoptDraft!(text),
                          onAdoptPartial: widget.onAdoptPartial,
                        ),
                      )
                    : _showSynthesis
                        ? _buildSynthesisPreview(context)
                        : _buildGroupsList(context, sideBySide),
              ),
              _buildFooter(context),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildToolbar(BuildContext context, int currentIdx, int diffCount) {
    final s = widget.session;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: MozeStyle.gutter,
        vertical: 6,
      ),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: _compareHairline(context))),
      ),
      child: Wrap(
        spacing: 8,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          if (widget.showInternalBackButton)
            IconButton(
              tooltip: mozeT(context, 'Back to chat', '返回对话'),
              icon: const Icon(Icons.arrow_back_rounded),
              onPressed: widget.onClose,
            ),
          Text(
            diffCount == 0
                ? mozeT(context, 'No differences', '内容一致')
                : mozeT(
                    context,
                    'Diff $currentIdx / $diffCount',
                    '第 $currentIdx / $diffCount 处差异',
                  ),
            style: Theme.of(context).textTheme.titleSmall,
          ),
          IconButton(
            tooltip: mozeT(context, 'Previous diff (K)', '上一处差异 (K)'),
            icon: const Icon(Icons.keyboard_arrow_up_rounded),
            onPressed: diffCount > 0 ? () => _stepDiff(-1) : null,
          ),
          IconButton(
            tooltip: mozeT(context, 'Next diff (J)', '下一处差异 (J)'),
            icon: const Icon(Icons.keyboard_arrow_down_rounded),
            onPressed: diffCount > 0 ? () => _stepDiff(1) : null,
          ),
          FilterChip(
            label: Text(mozeT(context, 'Diffs only', '仅看差异')),
            selected: s.diffOnly,
            onSelected: (v) => setState(() {
              s.diffOnly = v;
              s.recompute();
            }),
          ),
          OutlinedButton.icon(
            onPressed: () => setState(() {
              s.swapSides();
            }),
            icon: const Icon(Icons.swap_horiz_rounded, size: 18),
            label: Text(mozeT(context, 'Swap A/B', '交换左右')),
          ),
          TextButton(
            onPressed: () => setState(() => _showSynthesis = !_showSynthesis),
            child: Text(
              _showSynthesis
                  ? mozeT(context, 'Back to diff', '返回对照')
                  : mozeT(context, 'Preview synthesis', '预览综合稿'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCandidateHeaders(BuildContext context, bool sideBySide) {
    final s = widget.session;
    Widget card(MozeCompareCandidate c, String side, bool isLeft) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: _compareHairline(context)),
        ),
        child: Row(
          children: [
            MozeStatusLabel(side, tone: MozeTone.active),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                _candidateShortLabel(c),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: MozeStyle.metadata(context)
                    .copyWith(color: Theme.of(context).colorScheme.onSurface),
              ),
            ),
            IconButton(
              tooltip: mozeT(context, 'Jump to source', '跳回原消息'),
              icon: const Icon(Icons.open_in_new_rounded, size: 16),
              onPressed: () => widget.onJumpToSource(c),
            ),
            if (widget.onPickReplacement != null)
              IconButton(
                tooltip: mozeT(context, 'Replace side', '替换这一侧'),
                icon: const Icon(Icons.change_circle_outlined, size: 16),
                onPressed: () => widget.onPickReplacement!(isLeft),
              ),
          ],
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(
        MozeStyle.gutter,
        8,
        MozeStyle.gutter,
        8,
      ),
      child: sideBySide
          ? Row(
              children: [
                Expanded(child: card(s.left, 'A', true)),
                const SizedBox(width: MozeStyle.inset),
                Expanded(child: card(s.right, 'B', false)),
              ],
            )
          : Column(
              children: [
                card(s.left, 'A', true),
                const SizedBox(height: 6),
                card(s.right, 'B', false),
              ],
            ),
    );
  }

  Widget _buildGroupsList(BuildContext context, bool sideBySide) {
    final s = widget.session;
    final groups = s.result.groups;
    final diffOnly = s.diffOnly;

    final entries = <_CompareDisplayEntry>[];
    var eqStart = -1;
    var diffCounter = 0;

    void flushEqualRun(int endExclusive) {
      if (eqStart < 0) return;
      final count = endExclusive - eqStart;
      if (!diffOnly || _expandedEqualRuns.contains(eqStart)) {
        for (var i = eqStart; i < endExclusive; i++) {
          entries.add(_CompareDisplayEntry.group(groups[i], i, -1));
        }
      } else {
        entries.add(_CompareDisplayEntry.collapsed(eqStart, count));
      }
      eqStart = -1;
    }

    for (var i = 0; i < groups.length; i++) {
      final g = groups[i];
      if (!g.isDifferent) {
        eqStart = eqStart < 0 ? i : eqStart;
      } else {
        flushEqualRun(i);
        entries.add(_CompareDisplayEntry.group(g, i, diffCounter));
        diffCounter++;
      }
    }
    flushEqualRun(groups.length);

    return ListView.separated(
      controller: _scrollController,
      padding: const EdgeInsets.fromLTRB(
        MozeStyle.gutter,
        4,
        MozeStyle.gutter,
        MozeStyle.gutter,
      ),
      itemCount: entries.length + (s.result.truncated ? 1 : 0),
      separatorBuilder: (_, __) => const SizedBox(height: MozeStyle.gap),
      itemBuilder: (ctx, index) {
        if (index >= entries.length) {
          return Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              OutlinedButton(
                onPressed: () => setState(() {
                  s.loadMoreBlocks();
                }),
                child: Text(mozeT(ctx, 'Load more blocks', '继续加载更多段落')),
              ),
              const SizedBox(width: 8),
              TextButton(
                onPressed: () => setState(() {
                  _cancelled = true;
                  s.recompute(isCancelled: () => _cancelled);
                }),
                child: Text(mozeT(ctx, 'Stop', '停止')),
              ),
            ],
          );
        }
        final entry = entries[index];
        if (entry.collapsedCount > 0) {
          return OutlinedButton.icon(
            onPressed: () =>
                setState(() => _expandedEqualRuns.add(entry.groupIndex)),
            icon: const Icon(Icons.unfold_more_rounded, size: 18),
            label: Text(
              mozeT(
                ctx,
                'Show ${entry.collapsedCount} identical blocks',
                '展开 ${entry.collapsedCount} 段相同内容',
              ),
            ),
          );
        }
        final g = entry.group!;
        final activeDiff =
            entry.diffOrder >= 0 && entry.diffOrder == _activeDiffCursor;
        final cardKey = entry.diffOrder >= 0
            ? _diffKeys.putIfAbsent(entry.diffOrder, () => GlobalKey())
            : null;
        return KeyedSubtree(
          key: cardKey,
          child: _buildGroupCard(ctx, g, sideBySide, activeDiff),
        );
      },
    );
  }

  Widget _buildGroupCard(
    BuildContext context,
    MozeCompareGroup group,
    bool sideBySide,
    bool activeDiff,
  ) {
    final s = widget.session;
    final pick = s.picks[group.index] ?? MozeComparePick.left;
    final scheme = Theme.of(context).colorScheme;
    final borderColor = activeDiff
        ? MozeStyle.color(context, MozeTone.active)
        : _compareHairline(context);

    Widget blockPane(
      MozeMarkdownBlock? block,
      List<MozeInlineSpan> spans,
      String sideLabel,
      bool isRemovedSide,
    ) {
      if (block == null) {
        return Container(
          padding: const EdgeInsets.all(MozeStyle.inset),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerHighest.withValues(alpha: 0.25),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Text(
            mozeT(context, '($sideLabel: absent)', '（$sideLabel 侧无对应段）'),
            style: MozeStyle.metadata(context),
          ),
        );
      }

      Widget textWidget;
      if (spans.isEmpty) {
        textWidget = MozeSelectableText(block.raw);
      } else {
        textWidget = Text.rich(
          TextSpan(
            style: DefaultTextStyle.of(context).style,
            children: [
              for (final span in spans)
                TextSpan(
                  text: span.kind == MozeInlineSpanKind.removed
                      ? '-${span.text}'
                      : span.kind == MozeInlineSpanKind.added
                          ? '+${span.text}'
                          : span.text,
                  style: _inlineSpanStyle(context, span.kind, isRemovedSide),
                ),
            ],
          ),
        );
      }

      if (block.kind == MozeCompareBlockKind.code ||
          block.kind == MozeCompareBlockKind.table) {
        textWidget = SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: textWidget,
        );
      }

      return Container(
        padding: const EdgeInsets.all(MozeStyle.inset),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHighest.withValues(alpha: 0.35),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              sideLabel,
              style: MozeStyle.metadata(context),
            ),
            const SizedBox(height: 4),
            textWidget,
          ],
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(MozeStyle.inset),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: borderColor,
          width: activeDiff ? 1.5 : 1,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (group.reorderedFromLeft) ...[
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Align(
                alignment: Alignment.centerLeft,
                child: MozeStatusLabel(
                  mozeT(context, 'Reordered', '仅调整顺序'),
                  tone: MozeTone.attention,
                ),
              ),
            ),
          ],
          if (sideBySide)
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: blockPane(group.left, group.leftSpans, 'A', true),
                ),
                const SizedBox(width: MozeStyle.inset),
                Expanded(
                  child: blockPane(group.right, group.rightSpans, 'B', false),
                ),
              ],
            )
          else ...[
            blockPane(group.left, group.leftSpans, 'A', true),
            const SizedBox(height: 8),
            blockPane(group.right, group.rightSpans, 'B', false),
          ],
          if (group.isDifferent) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                ChoiceChip(
                  label: Text(mozeT(context, 'Use A', '选 A')),
                  selected: pick == MozeComparePick.left,
                  onSelected: (_) => setState(
                      () => s.picks[group.index] = MozeComparePick.left),
                ),
                ChoiceChip(
                  label: Text(mozeT(context, 'Use B', '选 B')),
                  selected: pick == MozeComparePick.right,
                  onSelected: (_) => setState(
                      () => s.picks[group.index] = MozeComparePick.right),
                ),
                ChoiceChip(
                  label: Text(mozeT(context, 'Keep both', '保留两段')),
                  selected: pick == MozeComparePick.both,
                  onSelected: (_) => setState(
                      () => s.picks[group.index] = MozeComparePick.both),
                ),
                ChoiceChip(
                  label: Text(mozeT(context, 'Skip', '跳过')),
                  selected: pick == MozeComparePick.skip,
                  onSelected: (_) => setState(
                      () => s.picks[group.index] = MozeComparePick.skip),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  TextStyle? _inlineSpanStyle(
    BuildContext context,
    MozeInlineSpanKind kind,
    bool isRemovedSide,
  ) {
    switch (kind) {
      case MozeInlineSpanKind.equal:
        return null;
      case MozeInlineSpanKind.removed:
        final err = MozeStyle.color(context, MozeTone.error);
        return TextStyle(
          decoration: TextDecoration.underline,
          decorationColor: err,
          decorationThickness: 2,
          backgroundColor: err.withValues(alpha: isRemovedSide ? 0.14 : 0.1),
          fontWeight: FontWeight.w600,
        );
      case MozeInlineSpanKind.added:
        final active = MozeStyle.color(context, MozeTone.active);
        return TextStyle(
          decoration: TextDecoration.underline,
          decorationColor: active,
          decorationThickness: 2,
          backgroundColor: active.withValues(alpha: 0.14),
          fontWeight: FontWeight.w600,
        );
    }
  }

  Widget _buildSynthesisPreview(BuildContext context) {
    final segments = widget.session.buildSynthesis();
    if (segments.isEmpty) {
      return Center(
        child: MozeFeedback(
          kind: MozeFeedbackKind.empty,
          title: mozeT(context, 'No segments selected', '未选中任何段落'),
        ),
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.all(MozeStyle.gutter),
      itemCount: segments.length,
      separatorBuilder: (_, __) => const SizedBox(height: MozeStyle.gap),
      itemBuilder: (ctx, i) {
        final seg = segments[i];
        return Container(
          padding: const EdgeInsets.all(MozeStyle.inset),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: _compareHairline(ctx)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              MozeStatusLabel(
                seg.source.redactedLabel(includeSource: true),
                tone: MozeTone.neutral,
              ),
              const SizedBox(height: 6),
              MozeSelectableText(seg.markdown),
            ],
          ),
        );
      },
    );
  }

  Widget _buildFooter(BuildContext context) {
    final s = widget.session;
    return Container(
      padding: const EdgeInsets.fromLTRB(
        MozeStyle.gutter,
        8,
        MozeStyle.gutter,
        MozeStyle.inset,
      ),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: _compareHairline(context))),
      ),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        alignment: WrapAlignment.end,
        children: [
          if (widget.onSaveToContextFolder != null)
            OutlinedButton.icon(
              onPressed: () async {
                final segs = s.buildSynthesis();
                final md = s.synthesizeMarkdown();
                await widget.onSaveToContextFolder!(md, segs);
              },
              icon: const Icon(Icons.folder_copy_outlined, size: 18),
              label: Text(mozeT(context, 'Save to folder', '收进资料夹')),
            ),
          if (widget.onCreateEditableDoc != null)
            FilledButton.icon(
              onPressed: () async {
                final segs = s.buildSynthesis();
                await widget.onCreateEditableDoc!(s.left, s.right, segs);
              },
              icon: const Icon(Icons.edit_document, size: 18),
              label: Text(mozeT(context, 'Open as Editable Doc', '转为可编辑文稿')),
            ),
        ],
      ),
    );
  }
}

class _CompareDisplayEntry {
  const _CompareDisplayEntry._({
    this.group,
    required this.groupIndex,
    required this.diffOrder,
    required this.collapsedCount,
  });

  factory _CompareDisplayEntry.group(
    MozeCompareGroup group,
    int groupIndex,
    int diffOrder,
  ) =>
      _CompareDisplayEntry._(
        group: group,
        groupIndex: groupIndex,
        diffOrder: diffOrder,
        collapsedCount: 0,
      );

  factory _CompareDisplayEntry.collapsed(int groupIndex, int count) =>
      _CompareDisplayEntry._(
        groupIndex: groupIndex,
        diffOrder: -1,
        collapsedCount: count,
      );

  final MozeCompareGroup? group;
  final int groupIndex;
  final int diffOrder;
  final int collapsedCount;
}

class _CompareCloseIntent extends Intent {
  const _CompareCloseIntent();
}

class _CompareStepIntent extends Intent {
  const _CompareStepIntent(this.delta);
  final int delta;
}
