import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../app_icon.dart';
import '../../core/moze_bridge.dart';
import '../../moze_selectable_text.dart';
import 'iui_spec.dart';
import 'iui_tokens.dart';

/// Category F: Coding, Multi-File Viewer, File Tree, Task Logs, Error Locator,
/// Device Status, Phone↔Mac Handoff, and Permission Confirmation.

class IuiCodeTabsView extends StatefulWidget {
  const IuiCodeTabsView({required this.spec, super.key});
  final Map<String, Object?> spec;

  @override
  State<IuiCodeTabsView> createState() => _IuiCodeTabsViewState();
}

class _IuiCodeTabsViewState extends State<IuiCodeTabsView> {
  int _active = 0;
  bool _wrap = false;

  static TextSpan _highlightLine(String line, TextStyle base, bool dark) {
    final kwColor = dark ? const Color(0xFF9FB8EC) : const Color(0xFF2E5299);
    final strColor = dark ? const Color(0xFF8CC59A) : const Color(0xFF2D7040);
    final cmtColor = base.color?.withValues(alpha: 0.52);
    final numColor = dark ? const Color(0xFFE0B46C) : const Color(0xFF9B6418);

    final trim = line.trimLeft();
    if (trim.startsWith('//') || trim.startsWith('#') || trim.startsWith('--')) {
      return TextSpan(text: line, style: base.copyWith(color: cmtColor, fontStyle: FontStyle.italic));
    }
    final re = RegExp(
      r'''("[^"\\]*(?:\\.[^"\\]*)*"|'[^'\\]*(?:\\.[^'\\]*)*')|\b(final|const|var|let|class|return|if|else|for|while|switch|case|import|export|async|await|def|fun|val|func|struct|fn|SELECT|FROM|WHERE|void|bool|int|double|String|true|false|null|None)\b|\b(\d+(?:\.\d+)?)\b''',
    );
    final spans = <InlineSpan>[];
    var cursor = 0;
    for (final m in re.allMatches(line)) {
      if (m.start > cursor) {
        spans.add(TextSpan(text: line.substring(cursor, m.start), style: base));
      }
      final color = m.group(1) != null
          ? strColor
          : m.group(2) != null
              ? kwColor
              : numColor;
      spans.add(TextSpan(
        text: m.group(0),
        style: base.copyWith(color: color, fontWeight: m.group(2) != null ? FontWeight.w600 : FontWeight.w400),
      ));
      cursor = m.end;
    }
    if (cursor < line.length) spans.add(TextSpan(text: line.substring(cursor), style: base));
    return TextSpan(children: spans, style: base);
  }

  @override
  Widget build(BuildContext context) {
    final files = iuiMapList(widget.spec['files'] ?? widget.spec['tabs'], stringKey: 'path');
    final effective = files.isNotEmpty
        ? files
        : [
            {
              'path': iuiString(widget.spec['filename'] ?? widget.spec['lang']).isEmpty
                  ? 'snippet'
                  : iuiString(widget.spec['filename'] ?? widget.spec['lang']),
              'code': widget.spec['code'] ?? '',
              'note': widget.spec['note'] ?? '',
            },
          ];
    final idx = _active.clamp(0, effective.length - 1);
    final activeFile = effective[idx];
    final code = '${activeFile['code'] ?? ''}';
    final lines = code.split('\n');
    final note = iuiString(activeFile['note']);
    final scheme = Theme.of(context).colorScheme;
    final dark = IuiTokens.isDark(context);
    final mono = IuiTokens.monoStyle(context);

    final codeColumn = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < lines.length; i++)
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: _wrap ? MainAxisSize.max : MainAxisSize.min,
            children: [
              SizedBox(
                width: 30,
                child: Text(
                  '${i + 1}',
                  textAlign: TextAlign.right,
                  style: mono.copyWith(
                    color: scheme.onSurfaceVariant.withValues(alpha: 0.50),
                    fontSize: 11.5,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              if (_wrap)
                Expanded(child: Text.rich(_highlightLine(lines[i], mono, dark)))
              else
                Text.rich(_highlightLine(lines[i], mono, dark)),
            ],
          ),
      ],
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (effective.length > 1)
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (var i = 0; i < effective.length; i++)
                  Padding(
                    padding: const EdgeInsets.only(right: 6, bottom: 6),
                    child: IuiQuietChip(
                      dense: true,
                      label: iuiString(effective[i]['path']).split('/').last,
                      selected: i == idx,
                      onTap: () => setState(() => _active = i),
                    ),
                  ),
              ],
            ),
          ),
        RepaintBoundary(
          child: Container(
            padding: const EdgeInsets.fromLTRB(10, 8, 12, 10),
            decoration: BoxDecoration(
              color: IuiTokens.softSurface(scheme),
              borderRadius: BorderRadius.circular(IuiTokens.hairlineRadius),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '${iuiString(activeFile['path'])} · ${lines.length} ${mozeT(context, "lines", "行")}',
                        style: IuiTokens.metaStyle(context),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    TextButton(
                      onPressed: () => setState(() => _wrap = !_wrap),
                      child: Text(_wrap
                          ? mozeT(context, 'Scroll', '滚动')
                          : mozeT(context, 'Wrap', '换行')),
                    ),
                    IconButton(
                      tooltip: mozeT(context, 'Copy code', '复制代码'),
                      visualDensity: VisualDensity.compact,
                      onPressed: () => unawaited(Clipboard.setData(ClipboardData(text: code))),
                      icon: const AppIcon(Icons.copy, size: 15),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                _wrap
                    ? codeColumn
                    : SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: codeColumn,
                      ),
              ],
            ),
          ),
        ),
        if (note.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(note, style: IuiTokens.metaStyle(context)),
          ),
      ],
    );
  }
}

class IuiFileTreeView extends StatefulWidget {
  const IuiFileTreeView({required this.spec, super.key});
  final Map<String, Object?> spec;

  @override
  State<IuiFileTreeView> createState() => _IuiFileTreeViewState();
}

class _IuiFileTreeViewState extends State<IuiFileTreeView> {
  final Set<String> _collapsed = {};

  @override
  Widget build(BuildContext context) {
    final nodes = iuiMapList(widget.spec['nodes'] ?? widget.spec['items'], stringKey: 'name');
    if (nodes.isEmpty) {
      return IuiStateView.empty(mozeT(context, 'Empty directory.', '暂无文件节点。'));
    }
    final scheme = Theme.of(context).colorScheme;

    Widget draw(Map<String, Object?> node, String path, int depth) {
      final name = iuiString(node['name'] ?? node['path']);
      final kids = iuiMapList(node['children'], stringKey: 'name');
      final isDir = kids.isNotEmpty || node['type'] == 'dir' || node['type'] == 'folder';
      final badge = iuiString(node['status'] ?? node['size']);
      final collapsed = _collapsed.contains(path);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(6),
            onTap: isDir
                ? () => setState(() {
                      if (!_collapsed.remove(path)) _collapsed.add(path);
                    })
                : null,
            child: Padding(
              padding: EdgeInsets.fromLTRB(depth * 16.0 + 4, 4, 6, 4),
              child: Row(
                children: [
                  AppIcon(
                    isDir
                        ? (collapsed ? Icons.folder_outlined : Icons.folder_open_outlined)
                        : Icons.insert_drive_file_outlined,
                    size: 16,
                    color: isDir ? scheme.primary : scheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Text(
                      name,
                      style: IuiTokens.monoStyle(context).copyWith(fontSize: 12.5),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (badge.isNotEmpty)
                    IuiMetaTag(
                      badge,
                      tone: badge == 'M' ? 'warn' : (badge == 'A' ? 'ok' : (badge == 'D' ? 'error' : 'neutral')),
                    ),
                ],
              ),
            ),
          ),
          if (isDir && !collapsed)
            for (var i = 0; i < kids.length; i++) draw(kids[i], '$path/$i', depth + 1),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [for (var i = 0; i < nodes.length; i++) draw(nodes[i], '$i', 0)],
    );
  }
}

class IuiTaskLogView extends StatefulWidget {
  const IuiTaskLogView({required this.spec, super.key});
  final Map<String, Object?> spec;

  @override
  State<IuiTaskLogView> createState() => _IuiTaskLogViewState();
}

class _IuiTaskLogViewState extends State<IuiTaskLogView> {
  String _level = 'all';
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final steps = iuiMapList(widget.spec['steps'], stringKey: 'label');
    final logs = iuiMapList(widget.spec['logs'], stringKey: 'text');
    final filtered = logs.where((l) => _level == 'all' || iuiString(l['level']).toLowerCase() == _level).toList();
    final shown = _expanded || filtered.length <= 6 ? filtered : filtered.take(6).toList();
    final scheme = Theme.of(context).colorScheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        IuiProvenanceCaption(mode: iuiString(widget.spec['mode']).isEmpty ? 'simulated' : iuiString(widget.spec['mode'])),
        for (final s in steps)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Row(
              children: [
                AppIcon(
                  s['state'] == 'done'
                      ? Icons.check_circle_outline
                      : s['state'] == 'error'
                          ? Icons.error_outline
                          : Icons.radio_button_unchecked,
                  size: 16,
                  color: IuiTokens.semanticInk(context, iuiString(s['state'])),
                ),
                const SizedBox(width: 8),
                Expanded(child: Text(iuiString(s['label']), style: IuiTokens.bodyStyle(context).copyWith(fontSize: 14))),
                Text(iuiString(s['duration']), style: IuiTokens.metaStyle(context)),
              ],
            ),
          ),
        if (logs.isNotEmpty) ...[
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            children: [
              for (final lv in ['all', 'info', 'warn', 'error'])
                IuiQuietChip(
                  dense: true,
                  label: lv.toUpperCase(),
                  selected: _level == lv,
                  onTap: () => setState(() => _level = lv),
                ),
            ],
          ),
          const SizedBox(height: 6),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: IuiTokens.softSurface(scheme),
              borderRadius: BorderRadius.circular(IuiTokens.hairlineRadius),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final l in shown)
                  MozeSelectableText(
                    '[${iuiString(l['level']).toUpperCase()}] ${iuiString(l['text'])}',
                    style: IuiTokens.monoStyle(
                      context,
                      color: iuiString(l['level']) == 'error'
                          ? IuiTokens.semanticInk(context, 'error')
                          : (iuiString(l['level']) == 'warn'
                              ? IuiTokens.semanticInk(context, 'warn')
                              : scheme.onSurface),
                    ).copyWith(fontSize: 11.5),
                  ),
              ],
            ),
          ),
          if (filtered.length > 6)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: () => setState(() => _expanded = !_expanded),
                child: Text(_expanded
                    ? mozeT(context, 'Collapse logs', '收起日志')
                    : mozeT(context, 'Show all ${filtered.length} lines', '展开全部 ${filtered.length} 行')),
              ),
            ),
        ],
      ],
    );
  }
}

class IuiErrorCardView extends StatelessWidget {
  const IuiErrorCardView({required this.spec, this.onAction, super.key});
  final Map<String, Object?> spec;
  final ValueChanged<String>? onAction;

  @override
  Widget build(BuildContext context) {
    final location = iuiString(spec['location'] ?? spec['file']);
    final message = iuiString(spec['message'] ?? spec['error']);
    final hint = iuiString(spec['hint'] ?? spec['fix']);
    final errColor = IuiTokens.semanticInk(context, 'error');
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
      decoration: BoxDecoration(
        border: Border(left: BorderSide(color: errColor.withValues(alpha: 0.72), width: 2.5)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (location.isNotEmpty)
            Text(location, style: IuiTokens.monoStyle(context, color: errColor).copyWith(fontWeight: FontWeight.w600)),
          if (message.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: MozeSelectableText(message, style: IuiTokens.bodyStyle(context).copyWith(fontSize: 14)),
            ),
          if (hint.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(hint, style: IuiTokens.metaStyle(context)),
            ),
          if (onAction != null && iuiString(spec['actionPrompt']).isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: TextButton(
                onPressed: () => onAction!(iuiString(spec['actionPrompt'])),
                child: Text(mozeT(context, 'Investigate fix', '定位并修复')),
              ),
            ),
        ],
      ),
    );
  }
}

class IuiDeviceStatusView extends StatelessWidget {
  const IuiDeviceStatusView({required this.spec, super.key});
  final Map<String, Object?> spec;

  @override
  Widget build(BuildContext context) {
    final meters = iuiMapList(spec['meters'] ?? spec['items'], stringKey: 'label');
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        IuiProvenanceCaption(
          extra: iuiString(spec['device']),
          mode: iuiString(spec['mode']).isEmpty ? 'simulated' : iuiString(spec['mode']),
        ),
        for (var i = 0; i < meters.length; i++) ...[
          if (i > 0) const SizedBox(height: 10),
          () {
            final m = meters[i];
            final pct = (iuiAsFiniteDouble(m['percent']) ?? 0).clamp(0.0, 100.0);
            final tone = pct >= 90 ? 'error' : (pct >= 75 ? 'warn' : 'info');
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(child: Text(iuiString(m['label']), style: IuiTokens.bodyStyle(context).copyWith(fontSize: 14.5))),
                    Text(iuiString(m['value'] ?? m['usedText']).isEmpty ? '${pct.round()}%' : iuiString(m['value'] ?? m['usedText']),
                        style: IuiTokens.metaStyle(context, color: scheme.onSurface)),
                  ],
                ),
                const SizedBox(height: 5),
                ClipRRect(
                  borderRadius: BorderRadius.circular(3),
                  child: LinearProgressIndicator(
                    value: pct / 100.0,
                    minHeight: 4.5,
                    color: IuiTokens.semanticInk(context, tone),
                    backgroundColor: IuiTokens.softSurface(scheme),
                  ),
                ),
              ],
            );
          }(),
        ],
      ],
    );
  }
}

class IuiHandoffView extends StatelessWidget {
  const IuiHandoffView({required this.spec, super.key});
  final Map<String, Object?> spec;

  @override
  Widget build(BuildContext context) {
    final from = iuiString(spec['from']).isEmpty ? 'Phone' : iuiString(spec['from']);
    final to = iuiString(spec['to']).isEmpty ? 'Mac' : iuiString(spec['to']);
    final files = iuiMapList(spec['files'] ?? spec['items'], stringKey: 'name');
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        IuiProvenanceCaption(mode: iuiString(spec['mode']).isEmpty ? 'preview' : iuiString(spec['mode'])),
        Row(
          children: [
            Text(from, style: IuiTokens.subtitleStyle(context).copyWith(fontSize: 15)),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: AppIcon(Icons.arrow_forward, size: 16, color: scheme.onSurfaceVariant),
            ),
            Text(to, style: IuiTokens.subtitleStyle(context).copyWith(fontSize: 15)),
          ],
        ),
        const SizedBox(height: 8),
        for (final f in files)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              children: [
                AppIcon(Icons.insert_drive_file_outlined, size: 16, color: scheme.onSurfaceVariant),
                const SizedBox(width: 8),
                Expanded(child: Text(iuiString(f['name']), style: IuiTokens.bodyStyle(context).copyWith(fontSize: 14))),
                Text(iuiString(f['size']), style: IuiTokens.metaStyle(context)),
                if (iuiString(f['state']).isNotEmpty) ...[
                  const SizedBox(width: 8),
                  IuiMetaTag(iuiString(f['state']), tone: iuiString(f['state']) == 'done' ? 'ok' : 'info'),
                ],
              ],
            ),
          ),
      ],
    );
  }
}

class IuiPermissionConfirmView extends StatefulWidget {
  const IuiPermissionConfirmView({
    required this.spec,
    this.readOnly = false,
    this.onDecision,
    super.key,
  });

  final Map<String, Object?> spec;
  final bool readOnly;
  final ValueChanged<bool>? onDecision;

  @override
  State<IuiPermissionConfirmView> createState() => _IuiPermissionConfirmViewState();
}

class _IuiPermissionConfirmViewState extends State<IuiPermissionConfirmView> {
  bool? _decision;

  @override
  Widget build(BuildContext context) {
    final target = iuiString(widget.spec['target'] ?? widget.spec['device']);
    final scopes = (widget.spec['scopes'] as List?)?.map((e) => '$e').toList() ?? const [];
    final risk = iuiString(widget.spec['risk']).isEmpty ? 'medium' : iuiString(widget.spec['risk']);
    final warnColor = IuiTokens.semanticInk(context, risk == 'high' ? 'error' : 'warn');
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
      decoration: BoxDecoration(
        border: Border(left: BorderSide(color: warnColor.withValues(alpha: 0.7), width: 2.5)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (target.isNotEmpty)
            Text(target, style: IuiTokens.subtitleStyle(context).copyWith(fontSize: 15.5)),
          for (final s in scopes)
            Padding(
              padding: const EdgeInsets.only(top: 3),
              child: Text('· $s', style: IuiTokens.bodyStyle(context, muted: true).copyWith(fontSize: 14)),
            ),
          const SizedBox(height: 8),
          if (_decision != null)
            IuiMetaTag(
              _decision!
                  ? mozeT(context, 'Allowed once', '已允许一次')
                  : mozeT(context, 'Denied', '已拒绝'),
              tone: _decision! ? 'ok' : 'neutral',
            )
          else if (!widget.readOnly)
            Wrap(
              spacing: 8,
              children: [
                TextButton(
                  onPressed: () {
                    setState(() => _decision = false);
                    widget.onDecision?.call(false);
                  },
                  child: Text(mozeT(context, 'Deny', '拒绝')),
                ),
                FilledButton.tonal(
                  onPressed: () {
                    setState(() => _decision = true);
                    widget.onDecision?.call(true);
                  },
                  child: Text(mozeT(context, 'Allow once', '仅本次允许')),
                ),
              ],
            ),
        ],
      ),
    );
  }
}
