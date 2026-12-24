import 'package:material_ui/material_ui.dart';

import '../../app_icon.dart';
import '../../core/moze_bridge.dart';
import 'iui_spec.dart';
import 'iui_tokens.dart';

/// Category E: Learning & Knowledge
/// Mind map / concept graph, language learning gloss card, historical & geo timeline.

class IuiMindMapView extends StatefulWidget {
  const IuiMindMapView({required this.spec, super.key});
  final Map<String, Object?> spec;

  @override
  State<IuiMindMapView> createState() => _IuiMindMapViewState();
}

class _IuiMindMapViewState extends State<IuiMindMapView> {
  final Set<String> _collapsed = {};
  String? _selectedNote;
  String? _selectedTitle;

  @override
  Widget build(BuildContext context) {
    final rootLabel = iuiString(widget.spec['root'] ?? widget.spec['topic'] ?? widget.spec['title']);
    final children = iuiMapList(widget.spec['branches'] ?? widget.spec['nodes'] ?? widget.spec['children'], stringKey: 'label');
    if (children.isEmpty && rootLabel.isEmpty) {
      return IuiStateView.empty(mozeT(context, 'No concept map nodes.', '暂无思维导图节点。'));
    }
    final scheme = Theme.of(context).colorScheme;
    final palette = IuiTokens.dataPalette(scheme);

    Widget buildNode(Map<String, Object?> node, String path, int depth, Color accent) {
      final label = iuiString(node['label'] ?? node['title']);
      final note = iuiString(node['note'] ?? node['detail']);
      final kids = iuiMapList(node['children'] ?? node['nodes'], stringKey: 'label');
      final isCollapsed = _collapsed.contains(path);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () => setState(() {
              if (kids.isNotEmpty) {
                if (!_collapsed.remove(path)) _collapsed.add(path);
              }
              if (note.isNotEmpty) {
                _selectedTitle = label;
                _selectedNote = note;
              }
            }),
            child: Padding(
              padding: EdgeInsets.fromLTRB(depth * 18.0, 5, 6, 5),
              child: Row(
                children: [
                  Container(
                    width: depth == 0 ? 9 : 6,
                    height: depth == 0 ? 9 : 6,
                    decoration: BoxDecoration(
                      color: kids.isEmpty ? accent.withValues(alpha: 0.65) : accent,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      label,
                      style: IuiTokens.bodyStyle(context).copyWith(
                        fontSize: depth == 0 ? 15 : 14,
                        fontWeight: depth == 0 ? FontWeight.w600 : FontWeight.w400,
                      ),
                    ),
                  ),
                  if (kids.isNotEmpty)
                    AppIcon(
                      isCollapsed ? Icons.chevron_right : Icons.expand_more,
                      size: 16,
                      color: scheme.onSurfaceVariant,
                    ),
                ],
              ),
            ),
          ),
          if (!isCollapsed)
            for (var i = 0; i < kids.length; i++)
              Container(
                margin: EdgeInsets.only(left: depth * 18.0 + 4),
                decoration: BoxDecoration(
                  border: Border(
                    left: BorderSide(color: accent.withValues(alpha: 0.25), width: 1),
                  ),
                ),
                child: buildNode(kids[i], '$path.$i', depth + 1, accent),
              ),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (rootLabel.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(rootLabel, style: IuiTokens.subtitleStyle(context).copyWith(fontSize: 16)),
          ),
        for (var i = 0; i < children.length; i++)
          buildNode(children[i], '$i', 0, palette[i % palette.length]),
        if (_selectedNote != null && _selectedNote!.isNotEmpty) ...[
          const IuiDivider(height: 16),
          Text(
            '${_selectedTitle ?? ""}: $_selectedNote',
            style: IuiTokens.metaStyle(context, color: scheme.onSurface),
          ),
        ],
      ],
    );
  }
}

class IuiLanguageStudyView extends StatefulWidget {
  const IuiLanguageStudyView({required this.spec, super.key});
  final Map<String, Object?> spec;

  @override
  State<IuiLanguageStudyView> createState() => _IuiLanguageStudyViewState();
}

class _IuiLanguageStudyViewState extends State<IuiLanguageStudyView> {
  bool _showMeaning = true;
  bool _showReading = true;
  int? _activeToken;

  @override
  Widget build(BuildContext context) {
    final phrase = iuiString(widget.spec['phrase'] ?? widget.spec['text'] ?? widget.spec['word']);
    final reading = iuiString(widget.spec['reading'] ?? widget.spec['phonetic'] ?? widget.spec['pronunciation']);
    final translation = iuiString(widget.spec['translation'] ?? widget.spec['meaning']);
    final grammar = iuiString(widget.spec['grammar'] ?? widget.spec['note']);
    final tokens = iuiMapList(widget.spec['tokens'] ?? widget.spec['words'], stringKey: 'word');
    final scheme = Theme.of(context).colorScheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          phrase,
          style: IuiTokens.titleStyle(context).copyWith(fontSize: 23, fontWeight: FontWeight.w600),
        ),
        if (_showReading && reading.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 3),
            child: Text(reading, style: IuiTokens.metaStyle(context)),
          ),
        if (_showMeaning && translation.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(translation, style: IuiTokens.bodyStyle(context, muted: true)),
          ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 6,
          children: [
            IuiQuietChip(
              dense: true,
              label: mozeT(context, 'Reading', '注音'),
              selected: _showReading,
              onTap: () => setState(() => _showReading = !_showReading),
            ),
            IuiQuietChip(
              dense: true,
              label: mozeT(context, 'Meaning', '释义'),
              selected: _showMeaning,
              onTap: () => setState(() => _showMeaning = !_showMeaning),
            ),
          ],
        ),
        if (tokens.isNotEmpty) ...[
          const SizedBox(height: 10),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (var i = 0; i < tokens.length; i++)
                IuiQuietChip(
                  dense: true,
                  label: iuiString(tokens[i]['word'] ?? tokens[i]['text']),
                  selected: _activeToken == i,
                  onTap: () => setState(() => _activeToken = _activeToken == i ? null : i),
                ),
            ],
          ),
          if (_activeToken != null && _activeToken! < tokens.length)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                [
                  iuiString(tokens[_activeToken!]['pos']),
                  iuiString(tokens[_activeToken!]['meaning'] ?? tokens[_activeToken!]['gloss']),
                ].where((s) => s.isNotEmpty).join(' · '),
                style: IuiTokens.metaStyle(context, color: scheme.onSurface),
              ),
            ),
        ],
        if (grammar.isNotEmpty) ...[
          const IuiDivider(height: 16),
          Text(grammar, style: IuiTokens.bodyStyle(context, muted: true).copyWith(fontSize: 14)),
        ],
      ],
    );
  }
}

class IuiHistoryTimelineView extends StatefulWidget {
  const IuiHistoryTimelineView({required this.spec, super.key});
  final Map<String, Object?> spec;

  @override
  State<IuiHistoryTimelineView> createState() => _IuiHistoryTimelineViewState();
}

class _IuiHistoryTimelineViewState extends State<IuiHistoryTimelineView> {
  int _selected = 0;

  @override
  Widget build(BuildContext context) {
    final events = iuiMapList(widget.spec['events'] ?? widget.spec['items'], stringKey: 'title');
    if (events.isEmpty) {
      return IuiStateView.empty(mozeT(context, 'No timeline events.', '暂无历史事件节点。'));
    }
    final idx = _selected.clamp(0, events.length - 1);
    final active = events[idx];
    final scheme = Theme.of(context).colorScheme;
    final accent = IuiTokens.dataPalette(scheme).first;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              for (var i = 0; i < events.length; i++)
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: IuiQuietChip(
                    dense: true,
                    dotColor: i == idx ? accent : null,
                    label: iuiString(events[i]['year'] ?? events[i]['date']),
                    selected: i == idx,
                    onTap: () => setState(() => _selected = i),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.only(left: 12),
          decoration: BoxDecoration(
            border: Border(
              left: BorderSide(color: accent.withValues(alpha: 0.65), width: 2),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    iuiString(active['year'] ?? active['date']),
                    style: IuiTokens.metaStyle(context, color: accent).copyWith(fontWeight: FontWeight.w700),
                  ),
                  if (iuiString(active['region'] ?? active['place']).isNotEmpty)
                    Text(iuiString(active['region'] ?? active['place']), style: IuiTokens.metaStyle(context)),
                ],
              ),
              const SizedBox(height: 3),
              Text(iuiString(active['title']), style: IuiTokens.subtitleStyle(context).copyWith(fontSize: 16)),
              if (iuiString(active['detail'] ?? active['summary']).isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    iuiString(active['detail'] ?? active['summary']),
                    style: IuiTokens.bodyStyle(context, muted: true).copyWith(fontSize: 14.5),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
