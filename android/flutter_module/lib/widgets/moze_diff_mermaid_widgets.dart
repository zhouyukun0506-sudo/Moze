import 'dart:async';

import 'package:fl_clash/ui/shape.dart';
import 'package:fl_clash/ui/surface.dart';
import 'package:fl_clash/ui/typography.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../app_icon.dart';
import 'moze_primitives.dart';

String _dmText(BuildContext context, String en, String zh) {
  final lang = Localizations.maybeLocaleOf(context)?.languageCode ?? 'zh';
  return lang == 'en' ? en : zh;
}

enum MozeDiffLineKind { header, hunk, added, removed, context }

class MozeDiffLine {
  const MozeDiffLine({
    required this.kind,
    required this.text,
    this.oldLineNo,
    this.newLineNo,
  });

  final MozeDiffLineKind kind;
  final String text;
  final int? oldLineNo;
  final int? newLineNo;
}

class MozeParsedDiff {
  const MozeParsedDiff({
    required this.lines,
    required this.addedCount,
    required this.removedCount,
  });

  final List<MozeDiffLine> lines;
  final int addedCount;
  final int removedCount;
}

final RegExp _hunkHeaderRe =
    RegExp(r'^@@\s+-(\d+)(?:,\d+)?\s+\+(\d+)(?:,\d+)?\s+@@');

MozeParsedDiff parseUnifiedDiff(String raw) {
  final out = <MozeDiffLine>[];
  var oldNo = 1;
  var newNo = 1;
  var added = 0;
  var removed = 0;
  for (final rawLine in raw.split('\n')) {
    final m = _hunkHeaderRe.firstMatch(rawLine);
    if (m != null) {
      oldNo = int.tryParse(m.group(1) ?? '1') ?? 1;
      newNo = int.tryParse(m.group(2) ?? '1') ?? 1;
      out.add(MozeDiffLine(kind: MozeDiffLineKind.hunk, text: rawLine));
      continue;
    }
    if (rawLine.startsWith('diff --git ') ||
        rawLine.startsWith('index ') ||
        rawLine.startsWith('--- ') ||
        rawLine.startsWith('+++ ')) {
      out.add(MozeDiffLine(kind: MozeDiffLineKind.header, text: rawLine));
      continue;
    }
    if (rawLine.startsWith('+')) {
      added += 1;
      out.add(MozeDiffLine(
        kind: MozeDiffLineKind.added,
        text: rawLine,
        newLineNo: newNo++,
      ));
      continue;
    }
    if (rawLine.startsWith('-')) {
      removed += 1;
      out.add(MozeDiffLine(
        kind: MozeDiffLineKind.removed,
        text: rawLine,
        oldLineNo: oldNo++,
      ));
      continue;
    }
    out.add(MozeDiffLine(
      kind: MozeDiffLineKind.context,
      text: rawLine,
      oldLineNo: oldNo++,
      newLineNo: newNo++,
    ));
  }
  return MozeParsedDiff(lines: out, addedCount: added, removedCount: removed);
}

class MozeDiffCodePanel extends StatefulWidget {
  const MozeDiffCodePanel({
    super.key,
    required this.code,
    this.language = 'diff',
  });

  final String code;
  final String language;

  @override
  State<MozeDiffCodePanel> createState() => _MozeDiffCodePanelState();
}

class _MozeDiffCodePanelState extends State<MozeDiffCodePanel> {
  bool? _splitOverride;
  bool _copied = false;
  Timer? _copyTimer;

  @override
  void dispose() {
    _copyTimer?.cancel();
    super.dispose();
  }

  void _copyDiff() {
    unawaited(Clipboard.setData(ClipboardData(text: widget.code)));
    _copyTimer?.cancel();
    setState(() => _copied = true);
    _copyTimer = Timer(const Duration(milliseconds: 1600), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final parsed = parseUnifiedDiff(widget.code);
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final level = context.raisedSurfaceLevel;

    final addBg = dark
        ? const Color(0xFF143523)
        : const Color(0xFFE7F7ED);
    final addFg = dark
        ? const Color(0xFF8BE2AD)
        : const Color(0xFF116329);
    final delBg = dark
        ? const Color(0xFF3E181D)
        : const Color(0xFFFCEAEB);
    final delFg = dark
        ? const Color(0xFFFFA5AC)
        : const Color(0xFFA40E26);
    final hunkBg = scheme.primaryContainer.withValues(alpha: dark ? 0.28 : 0.45);

    return LayoutBuilder(builder: (context, bounds) {
      final canSplit = bounds.maxWidth >= 600;
      final split = canSplit && (_splitOverride ?? true);
      final compact = bounds.maxWidth < 480;
      final mono = (compact ? AppTextStyle.footnote : AppTextStyle.subheadline)
          .of(context)
          .copyWith(fontFamily: 'monospace', height: 1.48);

      Widget renderLine(MozeDiffLine line) {
        final bg = switch (line.kind) {
          MozeDiffLineKind.added => addBg,
          MozeDiffLineKind.removed => delBg,
          MozeDiffLineKind.hunk => hunkBg,
          _ => Colors.transparent,
        };
        final fg = switch (line.kind) {
          MozeDiffLineKind.added => addFg,
          MozeDiffLineKind.removed => delFg,
          MozeDiffLineKind.hunk => scheme.primary,
          MozeDiffLineKind.header => scheme.onSurfaceVariant,
          MozeDiffLineKind.context => scheme.onSurface,
        };
        final oldLabel =
            line.oldLineNo != null ? '${line.oldLineNo}'.padLeft(3) : '   ';
        final newLabel =
            line.newLineNo != null ? '${line.newLineNo}'.padLeft(3) : '   ';
        return Container(
          width: double.infinity,
          color: bg,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '$oldLabel $newLabel ',
                style: mono.copyWith(
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.72),
                  fontSize: (mono.fontSize ?? 13) - 1,
                ),
              ),
              Expanded(
                child: Text(
                  line.text,
                  style: mono.copyWith(color: fg),
                ),
              ),
            ],
          ),
        );
      }

      Widget body;
      if (!split) {
        body = SelectionArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [for (final line in parsed.lines) renderLine(line)],
          ),
        );
      } else {
        final left = <MozeDiffLine>[];
        final right = <MozeDiffLine>[];
        for (final line in parsed.lines) {
          switch (line.kind) {
            case MozeDiffLineKind.removed:
              left.add(line);
            case MozeDiffLineKind.added:
              right.add(line);
            default:
              while (left.length < right.length) {
                left.add(const MozeDiffLine(
                    kind: MozeDiffLineKind.context, text: ''));
              }
              while (right.length < left.length) {
                right.add(const MozeDiffLine(
                    kind: MozeDiffLineKind.context, text: ''));
              }
              left.add(line);
              right.add(line);
          }
        }
        while (left.length < right.length) {
          left.add(
              const MozeDiffLine(kind: MozeDiffLineKind.context, text: ''));
        }
        while (right.length < left.length) {
          right.add(
              const MozeDiffLine(kind: MozeDiffLineKind.context, text: ''));
        }
        body = SelectionArea(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [for (final l in left) renderLine(l)],
                ),
              ),
              Container(width: 1, color: scheme.outlineVariant),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [for (final r in right) renderLine(r)],
                ),
              ),
            ],
          ),
        );
      }

      return Container(
        width: double.infinity,
        margin: const EdgeInsets.symmetric(vertical: 2),
        decoration: ShapeDecoration(
          color: level.colorOf(scheme),
          shape: AppShape.md,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              decoration: ShapeDecoration(
                color: level.next.colorOf(scheme),
                shape: AppShape.top(AppCorner.md),
              ),
              padding: const EdgeInsets.fromLTRB(12, 4, 8, 4),
              child: Row(
                children: [
                  Text(
                    widget.language.toUpperCase(),
                    style: Theme.of(context).textTheme.labelMedium?.copyWith(
                          color: scheme.onSurfaceVariant,
                          fontWeight: FontWeight.w600,
                        ),
                  ),
                  const SizedBox(width: 8),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: addBg,
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text('+${parsed.addedCount}',
                        style: TextStyle(
                            color: addFg,
                            fontSize: 11,
                            fontWeight: FontWeight.w600)),
                  ),
                  const SizedBox(width: 4),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: delBg,
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text('-${parsed.removedCount}',
                        style: TextStyle(
                            color: delFg,
                            fontSize: 11,
                            fontWeight: FontWeight.w600)),
                  ),
                  const Spacer(),
                  if (canSplit)
                    TextButton(
                      style: TextButton.styleFrom(
                        minimumSize: const Size(48, 36),
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                      ),
                      onPressed: () =>
                          setState(() => _splitOverride = !split),
                      child: Text(
                        split
                            ? _dmText(context, 'Unified', '单栏')
                            : _dmText(context, 'Split', '对比'),
                      ),
                    ),
                  ElasticPress(
                    child: IconButton(
                      tooltip: _copied
                          ? _dmText(context, 'Copied', '已复制')
                          : _dmText(context, 'Copy diff', '复制 Diff'),
                      onPressed: _copyDiff,
                      color: _copied ? scheme.primary : scheme.onSurfaceVariant,
                      icon: AppIcon(
                          _copied ? Icons.check : Icons.copy_outlined,
                          size: 16),
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: body,
            ),
          ],
        ),
      );
    });
  }
}

class MozeMermaidEdge {
  const MozeMermaidEdge({
    required this.from,
    required this.to,
    this.label = '',
  });

  final String from;
  final String to;
  final String label;
}

class MozeMermaidParsed {
  const MozeMermaidParsed({
    required this.kind,
    required this.nodes,
    required this.edges,
  });

  final String kind;
  final Map<String, String> nodes;
  final List<MozeMermaidEdge> edges;
}

final RegExp _mermaidEdgeRe = RegExp(
  r'^\s*([A-Za-z0-9_.-]+)(?:\[[^\]]*\]|\([^)]*\)|\{[^}]*\})?\s*'
  r'(-->|-\.->|==>|->|->>|-->>|--x|-x)\s*'
  r'(?:\|([^|]+)\|\s*)?'
  r'([A-Za-z0-9_.-]+)(?:\[[^\]]*\]|\([^)]*\)|\{[^}]*\})?'
  r'(?:\s*:\s*(.+))?$',
);

final RegExp _nodeDefRe = RegExp(
  r'([A-Za-z0-9_.-]+)\s*(?:\["?([^"\]]+)"?\]|\("?([^")]+)"?\)|\{"?([^"}]+)"?\})',
);

MozeMermaidParsed parseMermaidDiagram(String source) {
  final lines = source
      .split('\n')
      .map((l) => l.trim())
      .where((l) => l.isNotEmpty && !l.startsWith('%%'))
      .toList();
  var kind = 'Flowchart';
  if (lines.isNotEmpty) {
    final first = lines.first.toLowerCase();
    if (first.startsWith('sequencediagram')) {
      kind = 'Sequence';
    } else if (first.startsWith('statediagram')) {
      kind = 'State';
    } else if (first.startsWith('erdiagram')) {
      kind = 'ER Diagram';
    } else if (first.startsWith('classdiagram')) {
      kind = 'Class Diagram';
    }
  }
  final nodes = <String, String>{};
  final edges = <MozeMermaidEdge>[];

  for (final line in lines.skip(1)) {
    for (final m in _nodeDefRe.allMatches(line)) {
      final id = m.group(1)!;
      final label = (m.group(2) ?? m.group(3) ?? m.group(4) ?? id).trim();
      nodes[id] = label;
    }
    final em = _mermaidEdgeRe.firstMatch(line);
    if (em != null) {
      final from = em.group(1)!;
      final to = em.group(4)!;
      final label = (em.group(3) ?? em.group(5) ?? '').trim();
      nodes.putIfAbsent(from, () => from);
      nodes.putIfAbsent(to, () => to);
      edges.add(MozeMermaidEdge(from: from, to: to, label: label));
    }
  }
  return MozeMermaidParsed(kind: kind, nodes: nodes, edges: edges);
}

class MozeMermaidPanel extends StatefulWidget {
  const MozeMermaidPanel({super.key, required this.code});

  final String code;

  @override
  State<MozeMermaidPanel> createState() => _MozeMermaidPanelState();
}

class _MozeMermaidPanelState extends State<MozeMermaidPanel> {
  bool _showSource = false;
  bool _copied = false;
  Timer? _timer;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _copy() {
    unawaited(Clipboard.setData(ClipboardData(text: widget.code)));
    _timer?.cancel();
    setState(() => _copied = true);
    _timer = Timer(const Duration(milliseconds: 1600), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final parsed = parseMermaidDiagram(widget.code);
    final scheme = Theme.of(context).colorScheme;
    final level = context.raisedSurfaceLevel;

    return Container(
      width: double.infinity,
      margin: const EdgeInsets.symmetric(vertical: 2),
      decoration: ShapeDecoration(
        color: level.colorOf(scheme),
        shape: AppShape.md,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            decoration: ShapeDecoration(
              color: level.next.colorOf(scheme),
              shape: AppShape.top(AppCorner.md),
            ),
            padding: const EdgeInsets.fromLTRB(12, 4, 8, 4),
            child: Row(
              children: [
                AppIcon(Icons.account_tree_outlined,
                    size: 16, color: scheme.primary),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    'Mermaid · ${parsed.kind}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.labelMedium?.copyWith(
                          color: scheme.onSurfaceVariant,
                          fontWeight: FontWeight.w600,
                        ),
                  ),
                ),
                TextButton(
                  style: TextButton.styleFrom(
                    minimumSize: const Size(48, 36),
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  onPressed: () =>
                      setState(() => _showSource = !_showSource),
                  child: Text(_showSource
                      ? _dmText(context, 'Diagram', '图表')
                      : _dmText(context, 'Source', '源码')),
                ),
                ElasticPress(
                  child: IconButton(
                    tooltip: _copied
                        ? _dmText(context, 'Copied', '已复制')
                        : _dmText(context, 'Copy', '复制'),
                    onPressed: _copy,
                    color: _copied ? scheme.primary : scheme.onSurfaceVariant,
                    icon: AppIcon(
                        _copied ? Icons.check : Icons.copy_outlined,
                        size: 16),
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(12),
            child: _showSource || parsed.edges.isEmpty
                ? SelectionArea(
                    child: Text(
                      widget.code,
                      style: AppTextStyle.footnote
                          .of(context)
                          .copyWith(fontFamily: 'monospace', height: 1.5),
                    ),
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (parsed.nodes.isNotEmpty)
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            for (final entry in parsed.nodes.entries)
                              Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 10, vertical: 6),
                                decoration: BoxDecoration(
                                  color: scheme.surfaceContainerHighest,
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(
                                      color: scheme.outlineVariant),
                                ),
                                child: Text(
                                  entry.value,
                                  style: Theme.of(context)
                                      .textTheme
                                      .labelLarge
                                      ?.copyWith(color: scheme.onSurface),
                                ),
                              ),
                          ],
                        ),
                      const SizedBox(height: 10),
                      for (final edge in parsed.edges)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 3),
                          child: Row(
                            children: [
                              Flexible(
                                child: Text(
                                  parsed.nodes[edge.from] ?? edge.from,
                                  style: Theme.of(context)
                                      .textTheme
                                      .bodySmall
                                      ?.copyWith(
                                          fontWeight: FontWeight.w600,
                                          color: scheme.onSurface),
                                ),
                              ),
                              Padding(
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 6),
                                child: Text(
                                  edge.label.isEmpty
                                      ? '──▶'
                                      : '─[${edge.label}]─▶',
                                  style: Theme.of(context)
                                      .textTheme
                                      .labelSmall
                                      ?.copyWith(color: scheme.primary),
                                ),
                              ),
                              Flexible(
                                child: Text(
                                  parsed.nodes[edge.to] ?? edge.to,
                                  style: Theme.of(context)
                                      .textTheme
                                      .bodySmall
                                      ?.copyWith(
                                          fontWeight: FontWeight.w600,
                                          color: scheme.onSurface),
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}
