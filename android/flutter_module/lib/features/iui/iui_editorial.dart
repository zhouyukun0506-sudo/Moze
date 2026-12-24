import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../app_icon.dart';
import '../../core/moze_bridge.dart';
import '../../moze_selectable_text.dart';
import '../../widgets/chat_markdown.dart';
import 'iui_revision.dart';
import 'iui_spec.dart';
import 'iui_tokens.dart';

/// Category A: Editorial, inline interaction, glossary, TOC, bilingual compare,
/// editable snippet, callout annotations, and localized follow-up affordances.

class IuiInlineVarView extends StatelessWidget {
  const IuiInlineVarView({
    required this.spec,
    required this.value,
    required this.onChanged,
    this.readOnly = false,
    super.key,
  });

  final Map<String, Object?> spec;
  final double value;
  final ValueChanged<double> onChanged;
  final bool readOnly;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final prefix = iuiString(spec['prefix']);
    final suffix = iuiString(spec['suffix']);
    final unit = iuiString(spec['unit']);
    final step = (iuiAsFiniteDouble(spec['step']) ?? 1.0).abs();
    final min = iuiAsFiniteDouble(spec['min']) ?? 0.0;
    final max = iuiAsFiniteDouble(spec['max']) ?? 100.0;
    final display = IuiFormat.unit(value, unit);

    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 6,
      runSpacing: 4,
      children: [
        if (prefix.isNotEmpty) Text(prefix, style: IuiTokens.bodyStyle(context)),
        Container(
          decoration: BoxDecoration(
            color: IuiTokens.selectedFill(scheme),
            borderRadius: BorderRadius.circular(8),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (!readOnly)
                _MiniStepBtn(
                  icon: Icons.remove,
                  tooltip: mozeT(context, 'Decrease', '减少'),
                  onPressed: value - step >= min - 1e-9
                      ? () => onChanged((value - step).clamp(min, max).toDouble())
                      : null,
                ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: Text(
                  display,
                  style: IuiTokens.metricStyle(context, color: scheme.onSurface),
                ),
              ),
              if (!readOnly)
                _MiniStepBtn(
                  icon: Icons.add,
                  tooltip: mozeT(context, 'Increase', '增加'),
                  onPressed: value + step <= max + 1e-9
                      ? () => onChanged((value + step).clamp(min, max).toDouble())
                      : null,
                ),
            ],
          ),
        ),
        if (suffix.isNotEmpty) Text(suffix, style: IuiTokens.bodyStyle(context)),
      ],
    );
  }
}

class _MiniStepBtn extends StatelessWidget {
  const _MiniStepBtn({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => IconButton(
        tooltip: tooltip,
        visualDensity: VisualDensity.compact,
        constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
        padding: EdgeInsets.zero,
        iconSize: 16,
        onPressed: onPressed,
        icon: AppIcon(icon, size: 16),
      );
}

class IuiGlossaryView extends StatefulWidget {
  const IuiGlossaryView({
    required this.spec,
    this.pairedPhone = false,
    super.key,
  });

  final Map<String, Object?> spec;
  final bool pairedPhone;

  @override
  State<IuiGlossaryView> createState() => _IuiGlossaryViewState();
}

class _IuiGlossaryViewState extends State<IuiGlossaryView> {
  final Set<int> _open = {};

  @override
  Widget build(BuildContext context) {
    final items = iuiMapList(
      widget.spec['terms'] ?? widget.spec['items'],
      stringKey: 'term',
    );
    if (items.isEmpty) {
      return IuiStateView.empty(
        mozeT(context, 'No glossary entries.', '暂无术语解释。'),
      );
    }
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            for (var i = 0; i < items.length; i++)
              IuiQuietChip(
                label: iuiString(items[i]['term'] ?? items[i]['label']),
                selected: _open.contains(i),
                onTap: () => setState(() {
                  if (!_open.remove(i)) _open.add(i);
                }),
              ),
          ],
        ),
        for (var i = 0; i < items.length; i++)
          if (_open.contains(i))
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Container(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                decoration: BoxDecoration(
                  border: Border(
                    left: BorderSide(
                      color: scheme.primary.withValues(alpha: 0.45),
                      width: 2,
                    ),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      iuiString(items[i]['term'] ?? items[i]['label']),
                      style: IuiTokens.subtitleStyle(context).copyWith(fontSize: 15),
                    ),
                    const SizedBox(height: 3),
                    ChatMarkdown(
                      data: iuiString(items[i]['definition'] ?? items[i]['text']),
                      compact: true,
                      allowExternalResources: !widget.pairedPhone,
                    ),
                  ],
                ),
              ),
            ),
      ],
    );
  }
}

class IuiCalloutView extends StatelessWidget {
  const IuiCalloutView({
    required this.spec,
    this.pairedPhone = false,
    super.key,
  });

  final Map<String, Object?> spec;
  final bool pairedPhone;

  @override
  Widget build(BuildContext context) {
    final tone = iuiString(spec['tone'] ?? spec['level']).toLowerCase();
    final label = iuiString(spec['label'] ?? spec['heading']);
    final text = iuiString(spec['text'] ?? spec['body']);
    if (text.isEmpty && label.isEmpty) {
      return IuiStateView.empty(mozeT(context, 'Empty note.', '批注为空。'));
    }
    final accent = IuiTokens.semanticInk(
      context,
      tone.isEmpty ? 'info' : tone,
    );
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 6, 4, 6),
      decoration: BoxDecoration(
        border: Border(
          left: BorderSide(color: accent.withValues(alpha: 0.65), width: 2.5),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (label.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 3),
              child: Text(
                label,
                style: IuiTokens.metaStyle(context, color: accent).copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          if (text.isNotEmpty)
            ChatMarkdown(
              data: text,
              allowExternalResources: !pairedPhone,
            ),
        ],
      ),
    );
  }
}

class IuiTocView extends StatefulWidget {
  const IuiTocView({
    required this.spec,
    this.onSelectPrompt,
    super.key,
  });

  final Map<String, Object?> spec;
  final ValueChanged<String>? onSelectPrompt;

  @override
  State<IuiTocView> createState() => _IuiTocViewState();
}

class _IuiTocViewState extends State<IuiTocView> {
  int _active = 0;

  @override
  Widget build(BuildContext context) {
    final sections = iuiMapList(
      widget.spec['sections'] ?? widget.spec['items'],
      stringKey: 'title',
    );
    if (sections.isEmpty) {
      return IuiStateView.empty(mozeT(context, 'No outline items.', '暂无目录条目。'));
    }
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < sections.length; i++)
          () {
            final s = sections[i];
            final level = (iuiAsFiniteDouble(s['level']) ?? 1).round().clamp(1, 3);
            final selected = _active == i;
            return InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () {
                setState(() => _active = i);
                final prompt = iuiString(s['prompt']);
                if (prompt.isNotEmpty) widget.onSelectPrompt?.call(prompt);
              },
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  (level - 1) * 16.0 + 4,
                  6,
                  8,
                  6,
                ),
                child: Row(
                  children: [
                    Text(
                      '${i + 1}'.padLeft(2, '0'),
                      style: IuiTokens.metaStyle(
                        context,
                        color: selected ? scheme.primary : scheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        iuiString(s['title'] ?? s['label']),
                        style: IuiTokens.bodyStyle(context).copyWith(
                          fontSize: level == 1 ? 14.5 : 13.5,
                          fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                          color: selected ? scheme.onSurface : scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    if (iuiString(s['meta']).isNotEmpty)
                      Text(
                        iuiString(s['meta']),
                        style: IuiTokens.metaStyle(context),
                      ),
                  ],
                ),
              ),
            );
          }(),
        if (iuiString(sections[_active.clamp(0, sections.length - 1)]['summary']).isNotEmpty) ...[
          const IuiDivider(height: 14),
          Text(
            iuiString(sections[_active.clamp(0, sections.length - 1)]['summary']),
            style: IuiTokens.bodyStyle(context, muted: true).copyWith(fontSize: 14),
          ),
        ],
      ],
    );
  }
}

class IuiBilingualView extends StatefulWidget {
  const IuiBilingualView({required this.spec, super.key});
  final Map<String, Object?> spec;

  @override
  State<IuiBilingualView> createState() => _IuiBilingualViewState();
}

class _IuiBilingualViewState extends State<IuiBilingualView> {
  String _mode = 'parallel'; // parallel | source | target

  @override
  Widget build(BuildContext context) {
    final pairs = iuiMapList(widget.spec['pairs'] ?? widget.spec['items'], stringKey: 'source');
    final sourceLang = iuiString(widget.spec['sourceLang']).isEmpty
        ? mozeT(context, 'Original', '原文')
        : iuiString(widget.spec['sourceLang']);
    final targetLang = iuiString(widget.spec['targetLang']).isEmpty
        ? mozeT(context, 'Translation', '译文')
        : iuiString(widget.spec['targetLang']);

    final effectivePairs = pairs.isNotEmpty
        ? pairs
        : [
            if (iuiString(widget.spec['source']).isNotEmpty ||
                iuiString(widget.spec['target']).isNotEmpty)
              {
                'source': widget.spec['source'],
                'target': widget.spec['target'],
              },
          ];
    if (effectivePairs.isEmpty) {
      return IuiStateView.empty(mozeT(context, 'No bilingual passages.', '暂无对照内容。'));
    }

    return LayoutBuilder(builder: (context, c) {
      final wide = c.maxWidth >= 560;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 6,
            children: [
              IuiQuietChip(
                dense: true,
                label: mozeT(context, 'Parallel', '对照'),
                selected: _mode == 'parallel',
                onTap: () => setState(() => _mode = 'parallel'),
              ),
              IuiQuietChip(
                dense: true,
                label: sourceLang,
                selected: _mode == 'source',
                onTap: () => setState(() => _mode = 'source'),
              ),
              IuiQuietChip(
                dense: true,
                label: targetLang,
                selected: _mode == 'target',
                onTap: () => setState(() => _mode = 'target'),
              ),
            ],
          ),
          const SizedBox(height: 10),
          for (var i = 0; i < effectivePairs.length; i++) ...[
            if (i > 0) const IuiDivider(height: 18),
            if (_mode == 'parallel' && wide)
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(sourceLang, style: IuiTokens.metaStyle(context)),
                        const SizedBox(height: 3),
                        MozeSelectableText(
                          iuiString(effectivePairs[i]['source']),
                          style: IuiTokens.bodyStyle(context),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 24),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(targetLang, style: IuiTokens.metaStyle(context)),
                        const SizedBox(height: 3),
                        MozeSelectableText(
                          iuiString(effectivePairs[i]['target']),
                          style: IuiTokens.bodyStyle(context),
                        ),
                      ],
                    ),
                  ),
                ],
              )
            else
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (_mode != 'target') ...[
                    Text(sourceLang, style: IuiTokens.metaStyle(context)),
                    const SizedBox(height: 2),
                    MozeSelectableText(
                      iuiString(effectivePairs[i]['source']),
                      style: IuiTokens.bodyStyle(context),
                    ),
                  ],
                  if (_mode == 'parallel') const SizedBox(height: 6),
                  if (_mode != 'source') ...[
                    Text(targetLang, style: IuiTokens.metaStyle(context)),
                    const SizedBox(height: 2),
                    MozeSelectableText(
                      iuiString(effectivePairs[i]['target']),
                      style: IuiTokens.bodyStyle(context, muted: _mode == 'parallel'),
                    ),
                  ],
                ],
              ),
            if (iuiString(effectivePairs[i]['note']).isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 5),
                child: Text(
                  iuiString(effectivePairs[i]['note']),
                  style: IuiTokens.metaStyle(context),
                ),
              ),
          ],
        ],
      );
    });
  }
}

class IuiEditableSnippetView extends StatefulWidget {
  const IuiEditableSnippetView({
    required this.spec,
    this.readOnly = false,
    this.onAsk,
    super.key,
  });

  final Map<String, Object?> spec;
  final bool readOnly;
  final ValueChanged<String>? onAsk;

  @override
  State<IuiEditableSnippetView> createState() => _IuiEditableSnippetViewState();
}

class _IuiEditableSnippetViewState extends State<IuiEditableSnippetView> {
  late final String _original;
  late final TextEditingController _controller;
  bool _showDiff = false;
  int _diffMode = 2;

  @override
  void initState() {
    super.initState();
    _original = '${widget.spec['text'] ?? widget.spec['body'] ?? ''}';
    _controller = TextEditingController(text: _original);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dirty = _controller.text != _original;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const IuiProvenanceCaption(mode: 'preview'),
        if (_showDiff)
          IuiRevision(
            before: _original,
            after: _controller.text,
            mode: _diffMode,
            select: (m) => setState(() => _diffMode = m),
          )
        else
          TextField(
            controller: _controller,
            readOnly: widget.readOnly,
            maxLines: null,
            minLines: 3,
            style: IuiTokens.bodyStyle(context),
            decoration: InputDecoration(
              filled: true,
              fillColor: IuiTokens.softSurface(Theme.of(context).colorScheme),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(IuiTokens.hairlineRadius),
                borderSide: BorderSide.none,
              ),
              contentPadding: const EdgeInsets.all(12),
            ),
            onChanged: (_) => setState(() {}),
          ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 6,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (dirty)
              IuiQuietChip(
                dense: true,
                label: _showDiff
                    ? mozeT(context, 'Edit', '继续编辑')
                    : mozeT(context, 'Compare', '查看改动'),
                selected: _showDiff,
                onTap: () => setState(() => _showDiff = !_showDiff),
              ),
            if (dirty && !widget.readOnly)
              TextButton(
                onPressed: () => setState(() {
                  _controller.text = _original;
                  _showDiff = false;
                }),
                child: Text(mozeT(context, 'Reset', '还原')),
              ),
            TextButton.icon(
              onPressed: () {
                unawaited(Clipboard.setData(ClipboardData(text: _controller.text)));
                ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                  SnackBar(
                    content: Text(mozeT(context, 'Snippet copied', '已复制片段')),
                    duration: const Duration(seconds: 2),
                  ),
                );
              },
              icon: const AppIcon(Icons.copy, size: 15),
              label: Text(mozeT(context, 'Copy', '复制')),
            ),
            if (!widget.readOnly && widget.onAsk != null && dirty)
              TextButton.icon(
                onPressed: () => widget.onAsk!(
                  mozeT(
                    context,
                    'Polish this edited snippet:\n${_controller.text}',
                    '请润色我修改后的这段内容：\n${_controller.text}',
                  ),
                ),
                icon: const AppIcon(Icons.auto_awesome_outlined, size: 15),
                label: Text(mozeT(context, 'Refine', '追问润色')),
              ),
          ],
        ),
      ],
    );
  }
}

class IuiAskFollowUpView extends StatelessWidget {
  const IuiAskFollowUpView({
    required this.spec,
    required this.onPrompt,
    this.readOnly = false,
    super.key,
  });

  final Map<String, Object?> spec;
  final ValueChanged<String> onPrompt;
  final bool readOnly;

  @override
  Widget build(BuildContext context) {
    final prompts = iuiMapList(
      spec['prompts'] ?? spec['items'] ?? spec['suggestions'],
      stringKey: 'label',
    );
    if (prompts.isEmpty) return const SizedBox.shrink();
    final quote = iuiString(spec['quote'] ?? spec['excerpt']);
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (quote.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Container(
              padding: const EdgeInsets.only(left: 10),
              decoration: BoxDecoration(
                border: Border(
                  left: BorderSide(color: IuiTokens.hairline(scheme), width: 2),
                ),
              ),
              child: Text(quote, style: IuiTokens.metaStyle(context)),
            ),
          ),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            for (final p in prompts)
              IuiQuietChip(
                dense: true,
                leading: AppIcon(
                  Icons.subdirectory_arrow_right,
                  size: 14,
                  color: scheme.onSurfaceVariant,
                ),
                label: iuiString(p['label'] ?? p['text']),
                selected: false,
                onTap: readOnly
                    ? null
                    : () => onPrompt(
                          iuiString(p['prompt']).isNotEmpty
                              ? iuiString(p['prompt'])
                              : iuiString(p['label'] ?? p['text']),
                        ),
              ),
          ],
        ),
      ],
    );
  }
}
