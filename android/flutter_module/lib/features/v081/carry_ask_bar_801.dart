import 'package:material_ui/material_ui.dart';

import '../../core/moze_bridge.dart';
import '../../widgets/moze_product_motion.dart';
import 'carry_ask_801.dart';

bool v081IsZh(BuildContext context) =>
    Localizations.localeOf(context).languageCode.toLowerCase().startsWith('zh');

/// 带着问：挂在输入区 `contextRows` 上方的引用片段列表。
/// 1 条显示片段摘要；第 2 条起折成「已选 N 段」，展开后可调顺序、看实际发送内容、跳回来源或移除。
/// 只做引用展示与回调，从不修改原消息、也不修改主输入框未发文字草稿。
class CarryAskContextRow extends StatefulWidget {
  const CarryAskContextRow({
    super.key,
    required this.items,
    required this.onRemove,
    required this.onMove,
    required this.onJumpToSource,
    this.initiallyExpanded = false,
    this.onBuildActionDraft,
  });

  final List<CarryRefItem> items;
  final ValueChanged<CarryRefItem> onRemove;
  final void Function(int from, int to) onMove;
  final ValueChanged<CarryRefItem> onJumpToSource;
  final bool initiallyExpanded;
  final VoidCallback? onBuildActionDraft;

  @override
  State<CarryAskContextRow> createState() => _CarryAskContextRowState();
}

class _CarryAskContextRowState extends State<CarryAskContextRow> {
  late bool _expanded = widget.initiallyExpanded;

  @override
  void didUpdateWidget(covariant CarryAskContextRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.items.length <= 1) _expanded = false;
  }

  String _short(String s, int max) {
    final clean = s.trim().replaceAll(RegExp(r'\s+'), ' ');
    return clean.length <= max ? clean : '${clean.substring(0, max)}…';
  }

  Future<void> _showPayloadPreview(BuildContext context) async {
    final zh = v081IsZh(context);
    final payload = CarryAskStore.buildOutgoingBlock(widget.items, chinese: zh);
    await showDialog<void>(
      context: context,
      builder: (dctx) => AlertDialog(
        title: Text(mozeT(dctx, 'Actual text to be sent', '实际发送内容预览')),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520, maxHeight: 420),
          child: SingleChildScrollView(
            child: SelectableText(
              payload,
              key: const ValueKey('carry-payload-preview-text'),
              style: TextStyle(
                fontSize: 14,
                height: 1.55,
                color: Theme.of(dctx).colorScheme.onSurface,
              ),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dctx).pop(),
            child: Text(mozeT(dctx, 'Close', '关闭')),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final items = widget.items;
    if (items.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final zh = v081IsZh(context);
    final reduce = MediaQuery.disableAnimationsOf(context);
    final enterDur = reduce ? Duration.zero : MozeMotion.enter;
    final metaStyle = (theme.textTheme.bodySmall ?? const TextStyle()).copyWith(
      fontSize: 12,
      color: scheme.onSurfaceVariant,
      height: 1.4,
    );

    Widget jumpButton(CarryRefItem item) => TextButton.icon(
          key: ValueKey('carry-jump-${item.refId}'),
          onPressed: () => widget.onJumpToSource(item),
          style: TextButton.styleFrom(
            visualDensity: VisualDensity.compact,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          ),
          icon: const Icon(Icons.north_east, size: 14),
          label: Text(mozeT(context, 'Source', '跳回来源')),
        );

    Widget removeButton(CarryRefItem item) => IconButton(
          key: ValueKey('carry-remove-${item.refId}'),
          tooltip: mozeT(context, 'Remove quote', '移除引用'),
          onPressed: () => widget.onRemove(item),
          icon: Icon(Icons.close, size: 16, color: scheme.onSurfaceVariant),
          visualDensity: VisualDensity.compact,
          constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
        );

    return Container(
      key: const ValueKey('carry-ask-bar'),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.55)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          // 头部摘要：2 条及以上折叠成「已选 N 段」
          InkWell(
            key: ValueKey(items.length >= 2
                ? 'carry-ask-summary'
                : 'carry-ask-single'),
            borderRadius: BorderRadius.circular(12),
            onTap: items.length >= 2
                ? () => setState(() => _expanded = !_expanded)
                : () => widget.onJumpToSource(items.first),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 6, 6, 6),
              child: Row(
                children: [
                  Icon(Icons.format_quote, size: 16, color: scheme.primary),
                  const SizedBox(width: 6),
                  Expanded(
                    child: items.length >= 2
                        ? Text(
                            zh
                                ? '已选 ${items.length} 段'
                                : '${items.length} excerpts selected',
                            style: theme.textTheme.bodySmall?.copyWith(
                              fontWeight: FontWeight.w600,
                              color: scheme.onSurface,
                            ),
                          )
                        : Text(
                            '${items.first.kind.labelZh()} · ${_short(items.first.excerpt, 24)}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.onSurface,
                            ),
                          ),
                  ),
                  if (items.length >= 2)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: Text(
                        _expanded
                            ? mozeT(context, 'Collapse', '收起')
                            : mozeT(context, 'Expand', '展开'),
                        style: metaStyle,
                      ),
                    ),
                  Icon(
                    items.length >= 2
                        ? (_expanded
                            ? Icons.expand_less
                            : Icons.expand_more)
                        : Icons.north_east,
                    size: 18,
                    color: scheme.onSurfaceVariant,
                  ),
                  if (items.length == 1) removeButton(items.first),
                ],
              ),
            ),
          ),
          () {
            final body = items.isEmpty || (items.length >= 2 && !_expanded)
                ? const SizedBox.shrink()
                : Padding(
                    padding: const EdgeInsets.fromLTRB(10, 0, 8, 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Divider(
                          height: 1,
                          color: scheme.outlineVariant.withValues(alpha: 0.5),
                        ),
                        const SizedBox(height: 6),
                        for (var i = 0; i < items.length; i++)
                          Padding(
                            key: ValueKey('carry-ref-${items[i].refId}'),
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        '${i + 1}. ${items[i].sourceLabel} · ${items[i].kind.labelZh()}',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: metaStyle.copyWith(
                                          fontWeight: FontWeight.w600,
                                          color: scheme.onSurfaceVariant,
                                        ),
                                      ),
                                    ),
                                    IconButton(
                                      key: ValueKey(
                                          'carry-up-${items[i].refId}'),
                                      tooltip: mozeT(
                                          context, 'Move up', '上移'),
                                      onPressed: i == 0
                                          ? null
                                          : () => widget.onMove(i, i - 1),
                                      icon: const Icon(
                                          Icons.arrow_upward,
                                          size: 16),
                                      visualDensity: VisualDensity.compact,
                                      constraints: const BoxConstraints(
                                          minWidth: 30, minHeight: 30),
                                    ),
                                    IconButton(
                                      key: ValueKey(
                                          'carry-down-${items[i].refId}'),
                                      tooltip: mozeT(
                                          context, 'Move down', '下移'),
                                      onPressed: i == items.length - 1
                                          ? null
                                          : () => widget.onMove(i, i + 1),
                                      icon: const Icon(
                                          Icons.arrow_downward,
                                          size: 16),
                                      visualDensity: VisualDensity.compact,
                                      constraints: const BoxConstraints(
                                          minWidth: 30, minHeight: 30),
                                    ),
                                    removeButton(items[i]),
                                  ],
                                ),
                                Text(
                                  _short(items[i].excerpt, 80),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 13,
                                    height: 1.5,
                                    color: scheme.onSurface,
                                  ),
                                ),
                                Align(
                                  alignment: Alignment.centerLeft,
                                  child: jumpButton(items[i]),
                                ),
                              ],
                            ),
                          ),
                        const SizedBox(height: 4),
                        Wrap(
                          spacing: 8,
                          runSpacing: 6,
                          children: [
                            OutlinedButton.icon(
                              key: const ValueKey('carry-preview-payload'),
                              onPressed: () => _showPayloadPreview(context),
                              style: OutlinedButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 10, vertical: 4),
                              ),
                              icon: const Icon(Icons.visibility_outlined,
                                  size: 15),
                              label: Text(mozeT(context, 'Preview actual send',
                                  '查看实际发送内容')),
                            ),
                            if (widget.onBuildActionDraft != null)
                              FilledButton.tonalIcon(
                                key: const ValueKey('carry-build-action-draft'),
                                onPressed: widget.onBuildActionDraft,
                                style: FilledButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 10, vertical: 4),
                                ),
                                icon: const Icon(Icons.event_note_outlined,
                                    size: 15),
                                label: Text(mozeT(context, 'Build action draft',
                                    '生成行动草案')),
                              ),
                          ],
                        ),
                      ],
                    ),
                  );
            return reduce
                ? body
                : AnimatedSize(
                    duration: enterDur,
                    curve: Curves.easeOutCubic,
                    alignment: Alignment.topCenter,
                    child: body,
                  );
          }(),
        ],
      ),
    );
  }
}
