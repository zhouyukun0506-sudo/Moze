import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../app_icon.dart';
import '../../core/moze_bridge.dart';
import '../../iui_math_plot.dart';
import '../../moze_selectable_text.dart';
import '../../widgets/chat_markdown.dart';
import '../../widgets/moze_primitives.dart';

/// True while a streaming message has opened an `intelligence-ui` fence but
/// has not closed it yet: the renderer must wait instead of failing early.
bool hasUnclosedIuiFence(String text) {
  final iuiOpen =
      RegExp(r'(?:```|~~~)\s*intelligence-ui').allMatches(text).length;
  final iuiClosed = RegExp(
          r'```intelligence-ui\s*[\s\S]*?```|~~~intelligence-ui\s*[\s\S]*?~~~')
      .allMatches(text)
      .length;
  if (iuiOpen > iuiClosed) return true;
  final htmlOpen = RegExp(r'(?:```|~~~)\s*html?\b', caseSensitive: false)
      .allMatches(text)
      .length;
  final htmlClosed = RegExp(r'```html?\b[\s\S]*?```|~~~html?\b[\s\S]*?~~~',
          caseSensitive: false)
      .allMatches(text)
      .length;
  return htmlOpen > htmlClosed;
}

/// Tolerant normalizer for bot-authored Intelligence-UI specs.
///
/// Bots emit many aliases (`graph`/`chart`, `question`/`q`, `expression`/
/// `formula`, list-of-strings or list-of-maps). The renderer should never drop
/// a payload because a producer used a different but obvious name.
Map<String, Object?> normalizeIuiSpec(Map<String, Object?> raw) {
  final spec = Map<String, Object?>.from(raw);
  final type = '${spec['type'] ?? ''}'.trim();
  const widgetTypes = {
    'Card',
    'Col',
    'Box',
    'Row',
    'Form',
    'ListView',
    'Text',
    'Title',
    'Caption',
    'Markdown',
    'Label',
    'Button',
    'Input',
    'Textarea',
    'Select',
    'Checkbox',
    'RadioGroup',
    'DatePicker',
    'TimePicker',
    'DayPicker',
    'Chart',
    'Divider',
    'Spacer',
    'Badge',
    'Progress',
  };
  if (widgetTypes.contains(type) && spec['kind'] == null) return spec;

  const aliases = <String, String>{
    'action': 'actions',
    'buttons': 'actions',
    'button-group': 'actions',
    'choices': 'actions',
    'inputs': 'form',
    'survey': 'form',
    'fields': 'form',
    'trivia': 'quiz',
    'q&a': 'quiz',
    'questions': 'quiz',
    'calc': 'calculator',
    'simulator': 'calculator',
    'equation': 'formula',
    'math': 'formula',
    'math_explorer': 'math-explorer',
    'math-explorer': 'math-explorer',
    'function-plot': 'function',
    'function_plot': 'function',
    'func': 'function',
    'curve': 'function',
    'curves': 'function',
    'math-plot': 'function',
    'parabola': 'function',
    'card-grid': 'cards',
    'cards-grid': 'cards',
    'list': 'cards',
    'items': 'cards',
    'compare': 'comparison',
    'metrics': 'dashboard',
    'kpi': 'dashboard',
    'key-value': 'kv',
    'key_value': 'kv',
    'info': 'kv',
    'facts': 'kv',
    'steps': 'progress',
    'timeline': 'progress',
    'health': 'status',
    'note': 'text',
    'flashcard': 'flashcards',
    'study': 'flashcards',
    'graph': 'chart',
    'plot': 'chart',
    'grid': 'table',
    'spreadsheet': 'table',
    'checklist': 'tasks',
    'todo': 'tasks',
    'todos': 'tasks',
    'faq': 'accordion',
    'flowchart': 'diagram',
    'flow': 'diagram',
    'tree': 'diagram',
    'snippet': 'code',
    'source': 'code',
    'images': 'gallery',
    'photos': 'gallery',
    'places': 'map',
    'location': 'map',
    'locations': 'map',
    'document': 'writing',
    'essay': 'writing',
    'html-widget': 'html',
    'iframe': 'html',
    'web': 'html',
    'markdown': 'text',
  };
  final rawKind = '${spec['kind'] ?? type}'.trim().toLowerCase();
  final kind = aliases[rawKind] ?? rawKind;
  spec['kind'] = kind;
  spec['title'] ??= spec['heading'] ?? spec['name'];
  spec['caption'] ??=
      spec['subtitle'] ?? spec['description'] ?? spec['summary'];
  spec['fallback_text'] ??=
      spec['fallbackText'] ?? spec['text'] ?? spec['body'];

  switch (kind) {
    case 'actions':
      final actions = _iuiMapList(
          spec['actions'] ??
              spec['buttons'] ??
              spec['choices'] ??
              spec['options'],
          stringKey: 'label');
      spec['actions'] = [
        for (var i = 0; i < actions.length; i++)
          {
            'label':
                '${actions[i]['label'] ?? actions[i]['title'] ?? actions[i]['text'] ?? 'Continue'}',
            'prompt':
                '${actions[i]['prompt'] ?? actions[i]['message'] ?? actions[i]['action'] ?? actions[i]['value'] ?? actions[i]['label'] ?? actions[i]['title'] ?? 'Continue'}',
            'id': '${actions[i]['id'] ?? 'a$i'}',
          }
      ];
      break;
    case 'form':
      final fields = _iuiMapList(
          spec['fields'] ??
              spec['inputs'] ??
              spec['questions'] ??
              spec['items'],
          stringKey: 'label');
      spec['fields'] = [
        for (var i = 0; i < fields.length; i++)
          {
            ...fields[i],
            'id':
                '${fields[i]['id'] ?? fields[i]['name'] ?? fields[i]['key'] ?? 'f$i'}',
            'label':
                '${fields[i]['label'] ?? fields[i]['title'] ?? fields[i]['name'] ?? 'Field ${i + 1}'}',
            'type': '${fields[i]['type'] ?? fields[i]['inputType'] ?? 'text'}',
            if (fields[i]['options'] is List)
              'options': [
                for (final option in fields[i]['options'] as List)
                  option is Map
                      ? {
                          'label':
                              '${option['label'] ?? option['text'] ?? option['value'] ?? ''}',
                          'value':
                              '${option['value'] ?? option['label'] ?? option['text'] ?? ''}',
                        }
                      : {'label': '$option', 'value': '$option'}
              ],
          }
      ];
      spec['useLabel'] ??=
          spec['submitLabel'] ?? spec['outputLabel'] ?? spec['buttonLabel'];
      break;
    case 'quiz':
      final questions = _iuiMapList(
          spec['questions'] ?? spec['cards'] ?? spec['items'] ?? spec['quiz'],
          stringKey: 'q');
      spec['questions'] = [
        for (var i = 0; i < questions.length; i++)
          {
            ...questions[i],
            'q':
                '${questions[i]['q'] ?? questions[i]['question'] ?? questions[i]['prompt'] ?? questions[i]['front'] ?? questions[i]['title'] ?? 'Question ${i + 1}'}',
            'a':
                '${questions[i]['a'] ?? questions[i]['answer'] ?? questions[i]['back'] ?? ''}',
            'options': [
              for (var j = 0;
                  j <
                      (questions[i]['options'] is List
                          ? (questions[i]['options'] as List).length
                          : (questions[i]['choices'] is List
                              ? (questions[i]['choices'] as List).length
                              : 0));
                  j++)
                () {
                  final source = questions[i]['options'] is List
                      ? (questions[i]['options'] as List)[j]
                      : (questions[i]['choices'] as List)[j];
                  if (source is Map) {
                    return {
                      'text':
                          '${source['text'] ?? source['label'] ?? source['value'] ?? ''}',
                      'label':
                          '${source['label'] ?? source['text'] ?? source['value'] ?? ''}',
                    };
                  }
                  return {'text': '$source', 'label': '$source'};
                }()
            ],
            'correctIndex': questions[i]['correctIndex'] ??
                questions[i]['answerIndex'] ??
                questions[i]['correct'] ??
                questions[i]['answer'],
            'explanation':
                '${questions[i]['explanation'] ?? questions[i]['why'] ?? questions[i]['a'] ?? questions[i]['answer'] ?? ''}',
          }
      ];
      break;
    case 'calculator':
      final sliders = _iuiMapList(
          spec['sliders'] ??
              spec['inputs'] ??
              spec['variables'] ??
              spec['params'],
          stringKey: 'label');
      spec['sliders'] = [
        for (var i = 0; i < sliders.length; i++)
          {
            ...sliders[i],
            'id':
                '${sliders[i]['id'] ?? sliders[i]['name'] ?? sliders[i]['key'] ?? 'v$i'}',
            'label':
                '${sliders[i]['label'] ?? sliders[i]['name'] ?? sliders[i]['title'] ?? 'Value ${i + 1}'}',
            if (sliders[i]['value'] == null && sliders[i]['default'] != null)
              'value': sliders[i]['default'],
          }
      ];
      spec['readouts'] = _iuiMapList(
          spec['readouts'] ??
              spec['outputs'] ??
              spec['results'] ??
              spec['metrics'],
          stringKey: 'label');
      spec['breakdown'] = _iuiMapList(
          spec['breakdown'] ?? spec['details'] ?? spec['steps'],
          stringKey: 'label');
      for (final group in [spec['readouts'], spec['breakdown']]) {
        if (group is! List) continue;
        for (var i = 0; i < group.length; i++) {
          if (group[i] is! Map) continue;
          final item = Map<String, Object?>.from(group[i] as Map);
          item['id'] ??= item['name'] ?? item['key'];
          item['expr'] ??=
              item['expression'] ?? item['formula'] ?? item['value'];
          group[i] = item;
        }
      }
      break;
    case 'formula':
    case 'math-explorer':
      spec['formula'] ??=
          spec['expression'] ?? spec['latex'] ?? spec['equation'];
      spec['steps'] = _iuiMapList(spec['steps'], stringKey: 'text');
      break;
    case 'cards':
    case 'comparison':
      final cards = _iuiMapList(
          spec['cards'] ?? spec['items'] ?? spec['entries'] ?? spec['options'],
          stringKey: 'title');
      spec['cards'] = [
        for (final card in cards)
          {
            ...card,
            'title': '${card['title'] ?? card['label'] ?? card['name'] ?? ''}',
            'subtitle':
                '${card['subtitle'] ?? card['description'] ?? card['text'] ?? ''}',
            'fields': _iuiFields(card),
          }
      ];
      break;
    case 'dashboard':
      final metrics = _iuiMapList(
          spec['metrics'] ?? spec['stats'] ?? spec['kpis'] ?? spec['items'],
          stringKey: 'label');
      spec['metrics'] = [
        for (final metric in metrics)
          {
            ...metric,
            'label':
                '${metric['label'] ?? metric['title'] ?? metric['name'] ?? ''}',
            'value':
                metric['value'] ?? metric['amount'] ?? metric['metric'] ?? '',
          }
      ];
      break;
    case 'chart':
      if (spec['series'] == null &&
          spec['data'] == null &&
          hasPlottableFunctionSpec(spec)) {
        spec['kind'] = 'function';
      } else {
        spec.addAll(_normalizeChart(spec));
      }
      break;
    case 'function':
      spec['expr'] ??=
          spec['expression'] ?? spec['formula'] ?? spec['equation'];
      break;
    case 'table':
      spec.addAll(_normalizeTable(spec));
      break;
    case 'tasks':
      final tasks = _iuiMapList(
          spec['items'] ?? spec['tasks'] ?? spec['checklist'],
          stringKey: 'label');
      spec['items'] = [
        for (var i = 0; i < tasks.length; i++)
          {
            ...tasks[i],
            'label':
                '${tasks[i]['label'] ?? tasks[i]['title'] ?? tasks[i]['text'] ?? 'Task ${i + 1}'}',
            'done': tasks[i]['done'] == true ||
                tasks[i]['completed'] == true ||
                tasks[i]['checked'] == true,
          }
      ];
      break;
    case 'accordion':
      final sections = _iuiMapList(
          spec['sections'] ?? spec['items'] ?? spec['faq'],
          stringKey: 'title');
      spec['sections'] = [
        for (final section in sections)
          {
            ...section,
            'title':
                '${section['title'] ?? section['question'] ?? section['label'] ?? ''}',
            'body':
                '${section['body'] ?? section['answer'] ?? section['content'] ?? section['text'] ?? ''}',
          }
      ];
      break;
    case 'diagram':
      final nodes = _iuiMapList(spec['nodes'] ?? spec['steps'] ?? spec['items'],
          stringKey: 'label');
      spec['nodes'] = [
        for (var i = 0; i < nodes.length; i++)
          {
            ...nodes[i],
            'label':
                '${nodes[i]['label'] ?? nodes[i]['title'] ?? nodes[i]['name'] ?? nodes[i]['text'] ?? 'Step ${i + 1}'}',
            'detail':
                '${nodes[i]['detail'] ?? nodes[i]['description'] ?? nodes[i]['subtitle'] ?? ''}',
          }
      ];
      break;
    case 'code':
      spec['code'] ??= spec['source'] ?? spec['content'] ?? spec['snippet'];
      spec['lang'] ??= spec['language'];
      break;
    case 'gallery':
      final items = _iuiMapList(
          spec['items'] ?? spec['images'] ?? spec['photos'],
          stringKey: 'title');
      spec['items'] = [
        for (final item in items)
          {
            ...item,
            'title': '${item['title'] ?? item['label'] ?? item['alt'] ?? ''}',
            'subtitle':
                '${item['subtitle'] ?? item['description'] ?? item['caption'] ?? ''}',
            'url': item['url'] ?? item['src'] ?? item['image'],
          }
      ];
      break;
    case 'map':
      final markers = _iuiMapList(
          spec['markers'] ?? spec['places'] ?? spec['points'] ?? spec['items'],
          stringKey: 'label');
      spec['markers'] = [
        for (final marker in markers)
          {
            ...marker,
            'label':
                '${marker['label'] ?? marker['title'] ?? marker['name'] ?? ''}',
            'detail':
                '${marker['detail'] ?? marker['subtitle'] ?? marker['description'] ?? ''}',
          }
      ];
      break;
    case 'status':
      final rows = _iuiMapList(
          spec['items'] ?? spec['rows'] ?? spec['entries'] ?? spec['checks'],
          stringKey: 'label');
      spec['items'] = [
        for (final row in rows)
          {
            ...row,
            'label': '${row['label'] ?? row['title'] ?? row['name'] ?? ''}',
            'state': '${row['state'] ?? row['status'] ?? 'info'}'.toLowerCase(),
            'value': '${row['value'] ?? row['text'] ?? ''}',
            'detail': '${row['detail'] ?? row['subtitle'] ?? ''}',
          }
      ];
      break;
    case 'kv':
      final rows = _iuiMapList(
          spec['items'] ?? spec['fields'] ?? spec['pairs'] ?? spec['entries'],
          stringKey: 'label');
      spec['items'] = [
        for (final row in rows)
          {
            ...row,
            'label': '${row['label'] ?? row['key'] ?? row['title'] ?? ''}',
            'value': '${row['value'] ?? row['text'] ?? ''}',
          }
      ];
      break;
    case 'progress':
      final steps = _iuiMapList(
          spec['steps'] ?? spec['items'] ?? spec['stages'],
          stringKey: 'label');
      spec['steps'] = [
        for (final step in steps)
          {
            ...step,
            'label': '${step['label'] ?? step['title'] ?? step['name'] ?? ''}',
            'state': '${step['state'] ?? step['status'] ?? (step['done'] == true ? 'done' : 'pending')}'.toLowerCase(),
            'detail': '${step['detail'] ?? step['subtitle'] ?? ''}',
          }
      ];
      break;
    case 'metric':
      if (spec['value'] == null &&
          (spec['metrics'] != null || spec['items'] != null)) {
        spec['kind'] = 'dashboard';
        spec['metrics'] = _iuiMapList(spec['metrics'] ?? spec['items'],
            stringKey: 'label');
      }
      break;
    case 'usage':
      spec['service'] ??= spec['title'] ?? '';
      spec['meters'] = _iuiMapList(
          spec['meters'] ?? spec['items'] ?? spec['quotas'],
          stringKey: 'label');
      break;
    case 'link':
      spec['url'] ??= spec['href'] ?? spec['target'] ?? '';
      spec['label'] ??= spec['title'] ?? spec['url'] ?? '';
      break;
    case 'flashcards':
      final cards = _iuiMapList(
          spec['cards'] ?? spec['items'] ?? spec['questions'],
          stringKey: 'q');
      spec['cards'] = [
        for (var i = 0; i < cards.length; i++)
          {
            ...cards[i],
            'q':
                '${cards[i]['q'] ?? cards[i]['front'] ?? cards[i]['question'] ?? cards[i]['title'] ?? 'Card ${i + 1}'}',
            'a':
                '${cards[i]['a'] ?? cards[i]['back'] ?? cards[i]['answer'] ?? cards[i]['explanation'] ?? ''}',
          }
      ];
      break;
    case 'writing':
      spec['body'] ??= spec['text'] ?? spec['content'] ?? spec['markdown'];
      break;
    case 'html':
      spec['html'] ??= spec['content'] ?? spec['source'] ?? spec['markup'];
      break;
    case 'text':
      spec['text'] ??= spec['body'] ?? spec['markdown'];
      break;
  }
  spec['fallback_text'] ??=
      spec['fallbackText'] ?? spec['text'] ?? spec['body'];
  return spec;
}

List<Map<String, Object?>> _iuiMapList(Object? value,
    {required String stringKey}) {
  if (value is Map) {
    return [
      for (final entry in value.entries)
        entry.value is Map
            ? {
                ...Map<String, Object?>.from(entry.value as Map),
                stringKey:
                    '${Map<String, Object?>.from(entry.value as Map)[stringKey] ?? entry.key}'
              }
            : {stringKey: '${entry.key}', 'value': entry.value}
    ];
  }
  if (value is! List) return const [];
  final out = <Map<String, Object?>>[];
  for (final item in value) {
    if (item is Map) {
      out.add(Map<String, Object?>.from(item));
    } else if (item != null) {
      out.add({stringKey: '$item'});
    }
  }
  return out;
}

List<Map<String, Object?>> _iuiFields(Map<String, Object?> card) {
  final source =
      card['fields'] ?? card['facts'] ?? card['attributes'] ?? card['data'];
  if (source is Map) {
    return [
      for (final entry in source.entries)
        {'label': '${entry.key}', 'value': entry.value}
    ];
  }
  if (source is List) {
    return [
      for (final item in source)
        if (item is Map)
          {
            'label': '${item['label'] ?? item['name'] ?? item['key'] ?? ''}',
            'value': item['value'] ?? item['text'] ?? item['amount'] ?? '',
          }
        else if (item != null)
          {'label': '$item', 'value': ''}
    ];
  }
  return const [];
}

Map<String, Object?> _normalizeChart(Map<String, Object?> spec) {
  var labels = spec['labels'] ??
      spec['categories'] ??
      spec['xLabels'] ??
      spec['x'] ??
      const [];
  if (labels is! List) labels = const [];
  var series = spec['series'] ?? spec['datasets'] ?? spec['values'];
  if (series is Map) series = [series];
  final data = spec['data'];
  if (series == null && data is Map) {
    final keys = data.keys.map((key) => '$key').toList();
    if (data.values.every((value) => value is List)) {
      series = [
        for (final entry in data.entries)
          {'name': '${entry.key}', 'data': entry.value}
      ];
      if (labels.isEmpty) labels = keys;
    } else if (data.values.every((value) => value is num)) {
      if (labels.isEmpty) labels = keys;
      series = [
        {'name': '${spec['title'] ?? 'Series 1'}', 'data': data.values.toList()}
      ];
    }
  }
  if (series == null && data is List) {
    final list = data;
    if (list.isNotEmpty &&
        list.every((item) => item is Map && item['data'] is List)) {
      series = list;
    } else {
      series = [
        {'name': '${spec['title'] ?? 'Series 1'}', 'data': list}
      ];
    }
  }
  final normalized = <Map<String, Object?>>[];
  if (series is List) {
    for (var i = 0; i < series.length; i++) {
      final item = series[i];
      final map =
          item is Map ? Map<String, Object?>.from(item) : <String, Object?>{};
      var values =
          map['data'] ?? map['values'] ?? map['points'] ?? map['y'] ?? const [];
      if (values is Map) {
        if ((labels as List).isEmpty)
          labels = values.keys.map((key) => '$key').toList();
        values = values.values.toList();
      } else if (values is List) {
        values = [
          for (final point in values)
            point is num
                ? point
                : point is Map
                    ? point['y'] ?? point['value'] ?? point['v'] ?? 0
                    : 0
        ];
      } else {
        values = const [];
      }
      normalized.add({
        'name':
            '${map['name'] ?? map['label'] ?? map['title'] ?? 'Series ${i + 1}'}',
        'type': '${map['type'] ?? spec['type'] ?? spec['chartType'] ?? 'bar'}',
        'data': values,
      });
    }
  }
  return {
    'series': normalized,
    'labels': labels is List ? labels : const [],
    'type': '${spec['type'] ?? spec['chartType'] ?? 'bar'}',
  };
}

Map<String, Object?> _normalizeTable(Map<String, Object?> spec) {
  var columns =
      spec['columns'] ?? spec['headers'] ?? spec['fields'] ?? const [];
  final keys = <String>[];
  if (columns is List) {
    final labels = <String>[];
    for (final column in columns) {
      if (column is Map) {
        final map = Map<String, Object?>.from(column);
        labels.add(
            '${map['label'] ?? map['title'] ?? map['name'] ?? map['key'] ?? ''}');
        keys.add('${map['key'] ?? map['id'] ?? map['name'] ?? ''}');
      } else {
        labels.add('$column');
        keys.add('$column');
      }
    }
    columns = labels;
  } else if (columns is Map) {
    columns = columns.keys.map((key) => '$key').toList();
  } else {
    columns = const [];
  }
  final rows = spec['rows'] ?? spec['data'] ?? spec['items'] ?? const [];
  final normalizedRows = <Object?>[];
  if (rows is List) {
    for (final row in rows) {
      if (row is Map) {
        normalizedRows.add([
          for (var i = 0; i < columns.length; i++)
            row[keys.isNotEmpty && i < keys.length
                    ? keys[i]
                    : '${columns[i]}'] ??
                ''
        ]);
      } else {
        normalizedRows.add(row);
      }
    }
  }
  return {
    'columns': columns,
    'rows': normalizedRows,
  };
}

class FlutterIuiCard extends StatefulWidget {
  const FlutterIuiCard(
      {required this.messageId,
      required this.root,
      required this.rev,
      required this.onPress,
      required this.onPrompt,
      this.settledText,
      this.onOpenHtml,
      this.inlineHtmlPreview,
      this.pairedPhone = false,
      this.previewOnly = false,
      super.key});
  static bool defaultInlineHtmlPreview = true;
  final String messageId;
  final Map<String, Object?> root;
  final int rev;
  final String? settledText;
  final Future<void> Function(String ref, Map<String, Object?> values) onPress;
  final ValueChanged<String> onPrompt;
  final Future<void> Function(String title, String html, bool split)?
      onOpenHtml;
  final bool? inlineHtmlPreview;

  /// Render phone cards in-memory, bound to this grant's live transcript.
  /// Peer widget IDs must never resolve to Mac payloads or persist Mac state.
  final bool pairedPhone;

  /// Non-editable comparison pane. Keep labels, omit draft/submit affordances.
  final bool previewOnly;

  @override
  State<FlutterIuiCard> createState() => _FlutterIuiCardState();
}

class _FlutterIuiCardState extends State<FlutterIuiCard> {
  final Map<String, Object?> _values = {};
  final Map<String, TextEditingController> _controllers = {};
  final Map<String, int> _quizAnswers = {};
  final Set<int> _hiddenChartSeries = {};
  bool _inlineHtmlExpanded = true;
  Map<String, Object?>? _resolvedRoot;

  @override
  void initState() {
    super.initState();
    unawaited(_resolvePayload());
  }

  Map<String, Object?> get _root =>
      normalizeIuiSpec(_resolvedRoot ?? widget.root);

  Widget _markdown({required String data}) =>
      ChatMarkdown(data: data, allowExternalResources: !widget.pairedPhone);

  Future<void> _resolvePayload() async {
    if (widget.pairedPhone) return;
    final id = widget.root['widgetId'];
    if (id is String && id.isNotEmpty) {
      try {
        final stored = await mozeFrontendChannel
            .invokeMapMethod<String, Object?>('getWidgetPayload', {'id': id});
        final payload = stored?['widget'] ?? stored?['payload'] ?? stored;
        final root = payload is Map ? (payload['root'] ?? payload) : null;
        if (mounted && root is Map)
          setState(() => _resolvedRoot = Map<String, Object?>.from(root));
      } catch (_) {}
    }
    if (mounted) unawaited(_restoreState());
  }

  String get _stateKey {
    final kind = '${_root['kind'] ?? ''}'.toLowerCase();
    return '${kind == 'quiz' ? 'quiz' : 'tasks'}-${widget.messageId}';
  }

  Future<void> _restoreState() async {
    final kind = '${_root['kind'] ?? ''}'.toLowerCase();
    if (kind != 'quiz' && kind != 'tasks') return;
    try {
      final saved = await mozeFrontendChannel.invokeMapMethod<String, Object?>(
          'getWidgetState', {'key': _stateKey});
      if (!mounted) return;
      if (saved != null) {
        if (kind == 'quiz') {
          for (final entry in saved.entries) {
            final q = int.tryParse(entry.key.replaceFirst('q', ''));
            if (q != null && entry.value is num)
              _quizAnswers['q$q'] = (entry.value as num).toInt();
          }
        } else {
          for (final entry in saved.entries) {
            if (entry.value is bool) _values[entry.key] = entry.value;
          }
        }
      }
      setState(() {});
    } catch (_) {}
  }

  Future<void> _saveState() async {
    if (widget.pairedPhone) return;
    final kind = '${_root['kind'] ?? ''}'.toLowerCase();
    final value = kind == 'quiz'
        ? Map<String, Object?>.from(_quizAnswers)
        : Map<String, Object?>.from(_values);
    try {
      await mozeFrontendChannel.invokeMethod<void>(
          'saveWidgetState', {'key': _stateKey, 'state': value});
    } catch (_) {}
  }

  @override
  void dispose() {
    for (final c in _controllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  List<Map<String, Object?>> _items(Object? value) => value is List
      ? value.whereType<Map>().map((e) => Map<String, Object?>.from(e)).toList()
      : const [];

  Future<void> _press(String id) =>
      widget.onPress(id, Map<String, Object?>.from(_values));

  @override
  Widget build(BuildContext context) {
    final root = _root;
    final kind = '${root['kind'] ?? ''}'.toLowerCase();
    final title = '${root['title'] ?? ''}'.trim();
    final caption = '${root['caption'] ?? root['subtitle'] ?? ''}'.trim();
    final settled = widget.settledText;
    final passive = const {
      'text',
      'formula',
      'function',
      'math-explorer',
      'cards',
      'comparison',
      'dashboard',
      'chart',
      'table',
      'accordion',
      'diagram',
      'code',
      'weather',
      'finance',
      'sports',
      'shopping',
      'restaurant'
    }.contains(kind);
    final content =
        Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (title.isNotEmpty && !(widget.pairedPhone && _isWidgetTree(root) &&
              const {'Card', 'Col', 'Box', 'Form', 'ListView'}.contains(root['type'])))
        Text(title, style: Theme.of(context).textTheme.titleSmall),
      if (caption.isNotEmpty && !(widget.pairedPhone && _isWidgetTree(root) &&
              const {'Card', 'Col', 'Box', 'Form'}.contains(root['type']) && root['caption'] != null))
        Padding(
            padding: const EdgeInsets.only(top: 4, bottom: 8),
            child: Text(caption,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant))),
      if (kind == 'actions')
        ..._actionRows(_items(root['actions']))
      else if (kind == 'form')
        ..._formFields(_items(root['fields']), root)
      else if (kind == 'quiz')
        ..._quiz(_items(root['questions']))
      else if (kind == 'calculator')
        _calculator(root)
      else if (kind == 'formula' || kind == 'math-explorer')
        _formula(root)
      else if (kind == 'function')
        _function(root)
      else if (kind == 'cards' || kind == 'comparison')
        ..._cards(_items(root['cards']).isNotEmpty
            ? _items(root['cards'])
            : _items(root['items']))
      else if (kind == 'dashboard')
        _dashboard(root)
      else if (kind == 'chart')
        _previewable(mozeT(context, 'Chart', '图表'), _chart(root))
      else if (kind == 'table')
        _previewable(mozeT(context, 'Table', '表格'), _table(root))
      else if (kind == 'tasks')
        ..._taskRows(_items(root['items']))
      else if (kind == 'accordion')
        ..._accordion(_items(root['sections']))
      else if (kind == 'diagram')
        _previewable(mozeT(context, 'Diagram', '示意图'), _diagram(root))
      else if (kind == 'code')
        _code(root)
      else if (const {'weather', 'finance', 'sports', 'shopping', 'restaurant'}
          .contains(kind))
        _facts(root, kind)
      else if (kind == 'html')
        _htmlNotice(root)
      else if (kind == 'gallery')
        ..._gallery(root)
      else if (kind == 'map')
        _map(root)
      else if (kind == 'status')
        _statusCard(root)
      else if (kind == 'kv')
        _kvCard(root)
      else if (kind == 'progress')
        _progressCard(root)
      else if (kind == 'metric')
        _metricCard(root)
      else if (kind == 'usage')
        _usageCard(root)
      else if (kind == 'link')
        _linkCard(root)
      else if (kind == 'flashcards')
        ..._flashcards(_items(root['cards']))
      else if (kind == 'writing')
        ..._writing(root)
      else if (kind == 'text')
        _markdown(data: '${root['text'] ?? root['body'] ?? ''}')
      else if (_isWidgetTree(root))
        _node(root, settled: settled)
      else
        _unknownKind(root),
      if (settled != null)
        Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text('✓ $settled',
                style:
                    TextStyle(color: Theme.of(context).colorScheme.primary))),
    ]);
    if (passive) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: content,
      );
    }
    return Card(
      margin: EdgeInsets.zero,
      color: Theme.of(context).colorScheme.surfaceContainerLow,
      shape: const RoundedSuperellipseBorder(
          borderRadius: BorderRadius.all(Radius.circular(24))),
      child: Padding(padding: const EdgeInsets.all(16), child: content),
    );
  }

  List<Widget> _actionRows(List<Map<String, Object?>> actions) => [
        for (final action in actions)
          if (widget.previewOnly)
            Text('${action['label'] ?? action['prompt'] ?? ''}')
          else
          Padding(
              padding: const EdgeInsets.only(top: 6),
              child: ElasticPress(
                  child: FilledButton.tonal(
                      onPressed: () => widget.onPrompt(
                          '${action['prompt'] ?? action['label'] ?? ''}'),
                      child: Text(
                          '${action['label'] ?? action['prompt'] ?? 'Continue'}'))))
      ];

  List<Widget> _formFields(
          List<Map<String, Object?>> fields, Map<String, Object?> root) =>
      [
        for (var i = 0; i < fields.length; i++) _field(fields[i], i),
        if (!widget.previewOnly) const SizedBox(height: 8),
        if (!widget.previewOnly) ElasticPress(
            child: ElasticPress(
                child: FilledButton(
                    onPressed: () => widget.onPrompt(jsonEncode(_values)),
                    child: Text(
                        '${root['useLabel'] ?? root['outputLabel'] ?? 'Send'}')))),
      ];

  Widget _field(Map<String, Object?> field, int index) {
    final id = '${field['id'] ?? 'f$index'}';
    final label = '${field['label'] ?? id}';
    final type = '${field['type'] ?? 'text'}';
    if (type == 'select') {
      final options = field['options'] is List
          ? (field['options'] as List)
              .map((e) => e is Map ? '${e['label'] ?? e['value']}' : '$e')
              .toList()
          : <String>[];
      final selected =
          '${_values[id] ?? field['value'] ?? (options.isEmpty ? '' : options.first)}';
      _values[id] = selected;
      if (widget.pairedPhone) {
        // No popup route can outlive a grant and retain phone field values.
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label, style: Theme.of(context).textTheme.labelMedium),
          Wrap(spacing: 6, children: [
            for (final option in options.toSet())
              ChoiceChip(
                  label: Text(option),
                  selected: selected == option,
                  onSelected: (_) => setState(() => _values[id] = option)),
          ]),
        ]);
      }
      return Padding(
          padding: const EdgeInsets.only(top: 8),
          child: DropdownButtonFormField<String>(
            initialValue: options.contains(selected) ? selected : null,
            decoration: InputDecoration(labelText: label),
            items: [
              for (final option in options)
                DropdownMenuItem(value: option, child: Text(option)),
            ],
            onChanged: (value) {
              if (value != null) setState(() => _values[id] = value);
            },
          ));
    }
    final controller = _controllers.putIfAbsent(
        id, () => TextEditingController(text: '${field['value'] ?? ''}'));
    return Padding(
        padding: const EdgeInsets.only(top: 8),
        child: TextField(
          controller: controller,
          minLines: type == 'textarea' ? 3 : 1,
          maxLines: type == 'textarea' ? 6 : 1,
          decoration: InputDecoration(
              labelText: label, hintText: '${field['placeholder'] ?? ''}'),
          onChanged: (value) => _values[id] = value,
        ));
  }

  List<Widget> _quiz(List<Map<String, Object?>> questions) => [
        for (var i = 0; i < questions.length; i++) ...[
          Padding(
              padding: const EdgeInsets.only(top: 8, bottom: 4),
              child: Text('${questions[i]['q'] ?? ''}',
                  style: Theme.of(context).textTheme.titleSmall)),
          if (_items(questions[i]['options']).isEmpty &&
              '${questions[i]['a'] ?? questions[i]['explanation'] ?? ''}'
                  .trim()
                  .isNotEmpty) ...[
            () {
              final revealed = _values['reveal_$i'] == true;
              final answer =
                  '${questions[i]['a'] ?? questions[i]['explanation'] ?? ''}'
                      .trim();
              return Container(
                margin: const EdgeInsets.only(top: 4),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (revealed)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: MozeSelectableText(answer,
                            style: Theme.of(context).textTheme.bodyMedium),
                      ),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        onPressed: () {
                          setState(() => _values['reveal_$i'] = !revealed);
                          unawaited(_saveState());
                        },
                        icon: AppIcon(
                          revealed
                              ? Icons.visibility_off_outlined
                              : Icons.visibility_outlined,
                          size: 16,
                        ),
                        label: Text(revealed
                            ? mozeT(context, 'Hide answer', '收起答案')
                            : mozeT(context, 'Reveal answer', '查看答案')),
                      ),
                    ),
                  ],
                ),
              );
            }(),
          ] else ...[
            for (var j = 0; j < _items(questions[i]['options']).length; j++)
              Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: ElasticPress(
                      child: ElasticPress(
                          child: OutlinedButton(
                    onPressed: _quizAnswers.containsKey('q$i')
                        ? null
                        : () {
                            setState(() => _quizAnswers['q$i'] = j);
                            unawaited(_saveState());
                          },
                    style: _quizAnswers['q$i'] == j
                        ? OutlinedButton.styleFrom(
                            side: BorderSide(
                                color: Theme.of(context).colorScheme.primary,
                                width: 2))
                        : null,
                    child: Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                            '${_items(questions[i]['options'])[j]['text'] ?? _items(questions[i]['options'])[j]['label'] ?? ''}')),
                  )))),
            if (_quizAnswers.containsKey('q$i') &&
                '${questions[i]['explanation'] ?? ''}'.isNotEmpty)
              Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text('${questions[i]['explanation']}')),
          ],
        ]
      ];

  List<Widget> _flashcards(List<Map<String, Object?>> cards) =>
      _quiz(cards);

  Color _statusToneColor(BuildContext context, String state) {
    final scheme = Theme.of(context).colorScheme;
    switch (state.toLowerCase()) {
      case 'ok':
      case 'done':
      case 'ready':
      case 'success':
        return const Color(0xFF1F9D55);
      case 'warn':
      case 'warning':
      case 'running':
      case 'pending':
        return const Color(0xFFD97706);
      case 'error':
      case 'failed':
      case 'down':
        return scheme.error;
      default:
        return scheme.primary;
    }
  }

  IconData _statusToneIcon(String state) {
    switch (state.toLowerCase()) {
      case 'ok':
      case 'done':
      case 'ready':
      case 'success':
        return Icons.check_circle_outline;
      case 'warn':
      case 'warning':
        return Icons.warning_amber_rounded;
      case 'error':
      case 'failed':
      case 'down':
        return Icons.error_outline;
      case 'running':
        return Icons.autorenew;
      default:
        return Icons.info_outline;
    }
  }

  Widget _statusCard(Map<String, Object?> root) {
    final scheme = Theme.of(context).colorScheme;
    final summary = '${root['summary'] ?? ''}'.trim();
    final items = _items(root['items']);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (summary.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text(summary, style: Theme.of(context).textTheme.bodyMedium),
        ),
      for (final item in items)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: AppIcon(
                  _statusToneIcon('${item['state'] ?? 'info'}'),
                  size: 16,
                  color: _statusToneColor(context, '${item['state'] ?? 'info'}'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(children: [
                      Expanded(
                        child: Text(
                          '${item['label'] ?? ''}',
                          style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                        ),
                      ),
                      if ('${item['value'] ?? ''}'.trim().isNotEmpty)
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 2),
                          decoration: BoxDecoration(
                            color: _statusToneColor(
                                    context, '${item['state'] ?? 'info'}')
                                .withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            '${item['value']}',
                            style: Theme.of(context)
                                .textTheme
                                .labelSmall
                                ?.copyWith(
                                  color: _statusToneColor(
                                      context, '${item['state'] ?? 'info'}'),
                                  fontWeight: FontWeight.w700,
                                ),
                          ),
                        ),
                    ]),
                    if ('${item['detail'] ?? ''}'.trim().isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(
                          '${item['detail']}',
                          style: Theme.of(context)
                              .textTheme
                              .bodySmall
                              ?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
    ]);
  }

  Widget _kvCard(Map<String, Object?> root) {
    final scheme = Theme.of(context).colorScheme;
    final items = _items(root['items']);
    final note = '${root['note'] ?? ''}'.trim();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      for (final item in items)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                flex: 4,
                child: Text(
                  '${item['label'] ?? ''}',
                  style: Theme.of(context)
                      .textTheme
                      .bodySmall
                      ?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                flex: 6,
                child: MozeSelectableText(
                  '${item['value'] ?? '—'}',
                  textAlign: TextAlign.end,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                ),
              ),
              if (item['copyable'] == true &&
                  '${item['value'] ?? ''}'.trim().isNotEmpty)
                IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: mozeT(context, 'Copy', '复制'),
                  icon: const AppIcon(Icons.copy, size: 15),
                  onPressed: () {
                    unawaited(Clipboard.setData(
                        ClipboardData(text: '${item['value']}')));
                    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
                        content: Text(mozeT(context, 'Copied', '已复制')),
                        duration: const Duration(seconds: 2)));
                  },
                ),
            ],
          ),
        ),
      if (note.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(note,
              style: Theme.of(context)
                  .textTheme
                  .bodySmall
                  ?.copyWith(color: scheme.onSurfaceVariant)),
        ),
    ]);
  }

  Widget _progressCard(Map<String, Object?> root) {
    final scheme = Theme.of(context).colorScheme;
    final pctNum = (root['percent'] as num?)?.toDouble();
    final summary = '${root['summary'] ?? ''}'.trim();
    final steps = _items(root['steps']);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (pctNum != null) ...[
        Row(children: [
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(999),
              child: LinearProgressIndicator(
                value: (pctNum / 100.0).clamp(0.0, 1.0),
                minHeight: 7,
              ),
            ),
          ),
          const SizedBox(width: 10),
          Text('${pctNum.round()}%',
              style: Theme.of(context).textTheme.labelMedium),
        ]),
        const SizedBox(height: 8),
      ],
      if (summary.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Text(summary, style: Theme.of(context).textTheme.bodyMedium),
        ),
      for (final step in steps)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: AppIcon(
                _statusToneIcon('${step['state'] ?? 'pending'}'),
                size: 16,
                color: _statusToneColor(context, '${step['state'] ?? 'pending'}'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('${step['label'] ?? ''}',
                      style: Theme.of(context).textTheme.bodyMedium),
                  if ('${step['detail'] ?? ''}'.trim().isNotEmpty)
                    Text('${step['detail']}',
                        style: Theme.of(context)
                            .textTheme
                            .bodySmall
                            ?.copyWith(color: scheme.onSurfaceVariant)),
                ],
              ),
            ),
          ]),
        ),
    ]);
  }

  Widget _metricCard(Map<String, Object?> root) {
    final scheme = Theme.of(context).colorScheme;
    final value = '${root['value'] ?? ''}'.trim();
    final unit = '${root['unit'] ?? ''}'.trim();
    final delta = '${root['delta'] ?? ''}'.trim();
    final trend = '${root['trend'] ?? ''}'.toLowerCase();
    final detail = '${root['detail'] ?? ''}'.trim();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(crossAxisAlignment: CrossAxisAlignment.baseline, textBaseline: TextBaseline.alphabetic, children: [
        Flexible(
          child: Text(
            value.isEmpty ? '—' : value,
            style: Theme.of(context)
                .textTheme
                .headlineSmall
                ?.copyWith(fontWeight: FontWeight.w700),
          ),
        ),
        if (unit.isNotEmpty) ...[
          const SizedBox(width: 6),
          Text(unit,
              style: Theme.of(context)
                  .textTheme
                  .bodyMedium
                  ?.copyWith(color: scheme.onSurfaceVariant)),
        ],
        if (delta.isNotEmpty) ...[
          const SizedBox(width: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            decoration: BoxDecoration(
              color: (trend == 'down'
                      ? scheme.error
                      : trend == 'up'
                          ? const Color(0xFF1F9D55)
                          : scheme.primary)
                  .withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(999),
            ),
            child: Text(
              delta,
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: trend == 'down'
                        ? scheme.error
                        : trend == 'up'
                            ? const Color(0xFF1F9D55)
                            : scheme.primary,
                    fontWeight: FontWeight.w700,
                  ),
            ),
          ),
        ],
      ]),
      if (detail.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(detail,
              style: Theme.of(context)
                  .textTheme
                  .bodySmall
                  ?.copyWith(color: scheme.onSurfaceVariant)),
        ),
    ]);
  }

  Widget _usageCard(Map<String, Object?> root) {
    final scheme = Theme.of(context).colorScheme;
    final service = '${root['service'] ?? ''}'.trim();
    final badge = '${root['badge'] ?? root['status'] ?? ''}'.trim();
    final meters = _items(root['meters']);
    final note = '${root['note'] ?? ''}'.trim();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (service.isNotEmpty || badge.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Row(children: [
            if (service.isNotEmpty)
              Expanded(
                child: Text(service,
                    style: Theme.of(context)
                        .textTheme
                        .titleSmall
                        ?.copyWith(fontWeight: FontWeight.w700)),
              ),
            if (badge.isNotEmpty)
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: scheme.primaryContainer,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(badge,
                    style: Theme.of(context)
                        .textTheme
                        .labelSmall
                        ?.copyWith(color: scheme.onPrimaryContainer)),
              ),
          ]),
        ),
      for (final meter in meters) ...[
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Row(children: [
            Expanded(
              child: Text('${meter['label'] ?? ''}',
                  style: Theme.of(context).textTheme.bodyMedium),
            ),
            if ('${meter['usedText'] ?? ''}'.trim().isNotEmpty)
              Text('${meter['usedText']}',
                  style: Theme.of(context)
                      .textTheme
                      .labelMedium
                      ?.copyWith(color: scheme.onSurfaceVariant)),
          ]),
        ),
        if (meter['percent'] is num)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(999),
              child: LinearProgressIndicator(
                value: ((meter['percent'] as num).toDouble() / 100.0)
                    .clamp(0.0, 1.0),
                minHeight: 6,
                color: _statusToneColor(context, '${meter['tone'] ?? 'info'}'),
              ),
            ),
          ),
        if ('${meter['detail'] ?? meter['resetsAt'] ?? ''}'.trim().isNotEmpty)
          Text(
            '${meter['detail'] ?? meter['resetsAt']}',
            style: Theme.of(context)
                .textTheme
                .bodySmall
                ?.copyWith(color: scheme.onSurfaceVariant),
          ),
      ],
      if (note.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(note,
              style: Theme.of(context)
                  .textTheme
                  .bodySmall
                  ?.copyWith(color: scheme.onSurfaceVariant)),
        ),
    ]);
  }

  Widget _linkCard(Map<String, Object?> root) {
    final url = '${root['url'] ?? ''}'.trim();
    final label = '${root['label'] ?? url}'.trim();
    if (widget.pairedPhone) return Text(label.isEmpty ? url : label);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (url.isNotEmpty)
        Wrap(spacing: 8, runSpacing: 6, children: [
          FilledButton.tonalIcon(
            onPressed: () {
              unawaited(mozeFrontendChannel
                  .invokeMethod('openExternalUrl', {'url': url})
                  .catchError((_) => null));
            },
            icon: const AppIcon(Icons.open_in_new, size: 16),
            label: Text(label.isEmpty ? url : label),
          ),
          IconButton(
            tooltip: mozeT(context, 'Copy link', '复制链接'),
            onPressed: () {
              unawaited(Clipboard.setData(ClipboardData(text: url)));
              ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
                  content: Text(mozeT(context, 'Link copied', '已复制链接')),
                  duration: const Duration(seconds: 2)));
            },
            icon: const AppIcon(Icons.copy, size: 16),
          ),
        ]),
    ]);
  }

  List<Widget> _taskRows(List<Map<String, Object?>> items) => [
        for (var i = 0; i < items.length; i++)
          ElasticPress(
              child: ElasticPress(
                  child: CheckboxListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            value: _values['d$i'] as bool? ?? items[i]['done'] == true,
            title: Text('${items[i]['label'] ?? ''}'),
            onChanged: (value) {
              setState(() => _values['d$i'] = value ?? false);
              unawaited(_saveState());
            },
          )))
      ];

  Widget _calculator(Map<String, Object?> root) {
    final sliders = _items(root['sliders']);
    final readouts = _items(root['readouts']);
    final breakdown = _items(root['breakdown']);
    final values = <String, double>{};
    for (var i = 0; i < sliders.length; i++) {
      final slider = sliders[i];
      final id = '${slider['id'] ?? 'v$i'}';
      final min = (slider['min'] as num?)?.toDouble() ?? 0;
      final max = (slider['max'] as num?)?.toDouble() ?? 1;
      final rawVal = (_values[id] as num?)?.toDouble() ??
          (slider['value'] as num?)?.toDouble() ??
          min;
      final step = (slider['step'] as num?)?.toDouble();
      final effectiveStep = (step != null && step > 0)
          ? step
          : (max > min &&
                  (max - min) <= 500 &&
                  min == min.roundToDouble() &&
                  max == max.roundToDouble() &&
                  rawVal == rawVal.roundToDouble())
              ? 1.0
              : null;
      values[id] = _snapSliderValue(rawVal, min, max, effectiveStep);
    }
    final scope = Map<String, double>.from(values);
    final readoutValues = <double?>[];
    for (final readout in readouts) {
      final result = _evaluate(
          '${readout['expr'] ?? readout['expression'] ?? readout['formula'] ?? ''}',
          scope);
      readoutValues.add(result);
      final key = _calculatorKey(readout);
      if (key != null && result != null) scope[key] = result;
    }
    final breakdownValues = <double?>[];
    for (final row in breakdown) {
      final result = _evaluate(
          '${row['expr'] ?? row['expression'] ?? row['formula'] ?? ''}', scope);
      breakdownValues.add(result);
      final key = _calculatorKey(row);
      if (key != null && result != null) scope[key] = result;
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      for (var i = 0; i < sliders.length; i++)
        Builder(builder: (context) {
          final slider = sliders[i];
          final id = '${slider['id'] ?? 'v$i'}';
          final min = (slider['min'] as num?)?.toDouble() ?? 0;
          final max = (slider['max'] as num?)?.toDouble() ?? 1;
          final effectiveMax = max > min ? max : min + 1;
          final step = (slider['step'] as num?)?.toDouble();
          final effectiveStep = (step != null && step > 0)
              ? step
              : (max > min &&
                      (max - min) <= 500 &&
                      min == min.roundToDouble() &&
                      max == max.roundToDouble() &&
                      ((slider['value'] as num?)?.toDouble() ?? min) ==
                          (((slider['value'] as num?)?.toDouble() ?? min))
                              .roundToDouble())
                  ? 1.0
                  : null;
          final divisions = effectiveStep != null &&
                  ((effectiveMax - min) / effectiveStep).round() >= 1 &&
                  ((effectiveMax - min) / effectiveStep).round() <= 500
              ? ((effectiveMax - min) / effectiveStep).round()
              : null;
          final value = (values[id] ?? min).clamp(min, effectiveMax).toDouble();
          final decimals = value == value.roundToDouble()
              ? 0
              : (effectiveStep != null && effectiveStep < 1 ? 2 : 1);
          return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(children: [
                  Expanded(child: Text('${slider['label'] ?? id}')),
                  Text(value.toStringAsFixed(decimals))
                ]),
                ElasticPress(
                    child: Slider(
                        min: min,
                        max: effectiveMax,
                        divisions: divisions,
                        value: value,
                        onChanged: (next) => setState(() => _values[id] =
                            _snapSliderValue(
                                next, min, effectiveMax, effectiveStep)))),
              ]);
        }),
      for (var i = 0; i < readouts.length; i++)
        _fact('${readouts[i]['label'] ?? readouts[i]['id'] ?? ''}',
            readoutValues[i], '${readouts[i]['unit'] ?? ''}'),
      if (breakdown.isNotEmpty) const Divider(height: 20),
      for (var i = 0; i < breakdown.length; i++)
        _fact('${breakdown[i]['label'] ?? breakdown[i]['id'] ?? ''}',
            breakdownValues[i], '${breakdown[i]['unit'] ?? ''}'),
    ]);
  }

  String? _calculatorKey(Map<String, Object?> row) {
    final id = '${row['id'] ?? row['name'] ?? row['key'] ?? ''}'.trim();
    if (id.isNotEmpty) return id;
    final label = '${row['label'] ?? ''}'.trim();
    return RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$').hasMatch(label) ? label : null;
  }

  Widget _fact(String label, double? value, String unit) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(children: [
          Expanded(child: Text(label)),
          Text(
              value == null
                  ? '—'
                  : '${value.toStringAsFixed(value % 1 == 0 ? 0 : 2)}${unit.isEmpty ? '' : ' $unit'}',
              style: Theme.of(context).textTheme.titleSmall)
        ]),
      );

  List<Widget> _cards(List<Map<String, Object?>> cards) => [
        for (final item in cards)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(children: [
                  Expanded(
                      child: Text('${item['title'] ?? ''}',
                          style: Theme.of(context).textTheme.titleSmall)),
                  if (item['badge'] != null)
                    Chip(label: Text('${item['badge']}'))
                ]),
                if (item['subtitle'] != null) Text('${item['subtitle']}'),
                for (final field in _items(item['fields']))
                  _fieldFact('${field['label'] ?? ''}', field['value']),
                if (!widget.previewOnly && item['actionPrompt'] != null)
                  Align(
                      alignment: Alignment.centerRight,
                      child: ElasticPress(
                          child: FilledButton.tonal(
                              onPressed: () =>
                                  widget.onPrompt('${item['actionPrompt']}'),
                              child: Text(mozeT(context, 'Choose', '选择'))))),
              ],
            ),
          ),
      ];

  Widget _fieldFact(String label, Object? raw) {
    if (raw is num) return _fact(label, raw.toDouble(), '');
    final text = '${raw ?? ''}'.trim();
    final parsed = text.isEmpty ? null : double.tryParse(text);
    if (parsed != null) return _fact(label, parsed, '');
    if (text.contains('\n') || text.length > 48) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: Theme.of(context).textTheme.labelMedium),
            const SizedBox(height: 3),
            MozeSelectableText(text.isEmpty ? '—' : text,
                style: Theme.of(context).textTheme.bodyMedium),
          ],
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(children: [
        Expanded(child: Text(label)),
        Flexible(
          child: Text(text.isEmpty ? '—' : text,
              textAlign: TextAlign.end,
              style: Theme.of(context).textTheme.titleSmall),
        ),
      ]),
    );
  }

  double? _evaluate(String source, Map<String, double> values) =>
      evaluateMathExpression(source, values);

  List<Widget> _accordion(List<Map<String, Object?>> sections) => [
        for (final section in sections)
          ElasticPress(
              child: ElasticPress(
                  child: ExpansionTile(
            title: Text('${section['title'] ?? ''}'),
            children: [
              Padding(
                  padding: const EdgeInsets.all(12),
                  child: _markdown(data: '${section['body'] ?? ''}'))
            ],
          )))
      ];

  Widget _chart(Map<String, Object?> root) {
    var series = _items(root['series']);
    if (series.isEmpty && root['data'] is List) {
      series = [
        {'name': mozeT(context, 'Series 1', '系列 1'), 'data': root['data']}
      ];
    }
    final labels =
        (root['labels'] as List?)?.map((value) => '$value').toList() ??
            const <String>[];
    if (series.isEmpty) {
      return Text(mozeT(context, 'No chart data', '没有图表数据'));
    }
    final palette = [
      Theme.of(context).colorScheme.primary,
      Theme.of(context).colorScheme.tertiary,
      Theme.of(context).colorScheme.secondary,
      Theme.of(context).colorScheme.error,
    ];
    final visible = [
      for (var i = 0; i < series.length; i++)
        if (!_hiddenChartSeries.contains(i))
          (
            name:
                '${series[i]['name'] ?? mozeT(context, 'Series ${i + 1}', '系列 ${i + 1}')}',
            type: '${series[i]['type'] ?? root['type'] ?? 'bar'}',
            values: (series[i]['data'] as List? ?? const []).map((value) {
              if (value is List && value.length > 1)
                return (value[1] as num?)?.toDouble() ?? 0.0;
              return (value as num?)?.toDouble() ?? 0.0;
            }).toList(),
            color: palette[i % palette.length]
          ),
    ];
    final pointCount = visible.fold<int>(
        0, (count, item) => math.max(count, item.values.length));
    return LayoutBuilder(builder: (context, constraints) {
      final slots = math.max(labels.length, pointCount);
      final width = math.max(constraints.maxWidth, slots * 56.0);
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: SizedBox(
            height: 174,
            width: width,
            child: CustomPaint(
              painter: _IuiChartPainter(
                series: visible,
                axisColor: Theme.of(context).colorScheme.outlineVariant,
              ),
            ),
          ),
        ),
        if (labels.isNotEmpty)
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: SizedBox(
              width: width,
              child: Row(children: [
                for (final label in labels)
                  SizedBox(
                    width: width / labels.length,
                    child: Text(label,
                        textAlign: TextAlign.center,
                        maxLines: 2,
                        softWrap: true,
                        style: Theme.of(context).textTheme.labelSmall),
                  ),
              ]),
            ),
          ),
        if (series.length > 1)
          Wrap(
            spacing: 6,
            runSpacing: 2,
            children: [
              for (var i = 0; i < series.length; i++)
                FilterChip(
                  label: Text(
                      '${series[i]['name'] ?? mozeT(context, 'Series ${i + 1}', '系列 ${i + 1}')}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis),
                  selected: !_hiddenChartSeries.contains(i),
                  onSelected: (selected) => setState(() {
                    if (selected) {
                      _hiddenChartSeries.remove(i);
                    } else {
                      _hiddenChartSeries.add(i);
                    }
                  }),
                ),
            ],
          ),
      ]);
    });
  }

  Widget _previewable(String title, Widget child) =>
      widget.pairedPhone ? child : Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Align(
            alignment: Alignment.centerRight,
            child: IconButton(
              tooltip: mozeT(context, 'Enlarge $title', '放大$title'),
              visualDensity: VisualDensity.compact,
              onPressed: () => showDialog<void>(
                context: context,
                builder: (dialogContext) => Dialog.fullscreen(
                  child: SafeArea(
                    child: Column(children: [
                      Row(children: [
                        const SizedBox(width: 12),
                        Expanded(
                            child: Text(title,
                                style: Theme.of(dialogContext)
                                    .textTheme
                                    .titleLarge)),
                        IconButton(
                          tooltip: mozeT(dialogContext, 'Close', '关闭'),
                          onPressed: () => Navigator.pop(dialogContext),
                          icon: const AppIcon(Icons.close),
                        ),
                      ]),
                      Expanded(
                          child: SingleChildScrollView(
                              child: Padding(
                        padding: const EdgeInsets.all(20),
                        child: child,
                      ))),
                    ]),
                  ),
                ),
              ),
              icon: const AppIcon(Icons.open_in_full),
            ),
          ),
          child,
        ],
      );

  Widget _table(Map<String, Object?> root) {
    final columns = (root['columns'] as List?)?.map((e) => '$e').toList() ??
        const <String>[];
    final rows = root['rows'] as List? ?? const [];
    if (columns.isEmpty) return const SizedBox.shrink();
    return SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: DataTable(
          horizontalMargin: 8,
          columnSpacing: 16,
          columns: [for (final name in columns) DataColumn(label: Text(name))],
          rows: [
            for (final row in rows)
              DataRow(cells: [
                for (var i = 0; i < columns.length; i++)
                  DataCell(
                      Text(row is List && i < row.length ? '${row[i]}' : ''))
              ])
          ],
        ));
  }

  Widget _dashboard(Map<String, Object?> root) {
    final metrics = _items(root['metrics']);
    final note = '${root['note'] ?? ''}';
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Wrap(spacing: 8, runSpacing: 8, children: [
        for (final item in metrics)
          SizedBox(
            width: 145,
            child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('${item['label'] ?? ''}',
                          style: Theme.of(context).textTheme.labelMedium),
                      Text('${item['value'] ?? ''}',
                          style: Theme.of(context).textTheme.titleLarge),
                      if (item['delta'] != null)
                        Text('${item['delta']}',
                            style: TextStyle(
                                color: item['tone'] == 'up'
                                    ? Colors.green
                                    : item['tone'] == 'down'
                                        ? Theme.of(context).colorScheme.error
                                        : null)),
                    ])),
          )
      ]),
      if (note.isNotEmpty)
        Padding(padding: const EdgeInsets.only(top: 8), child: Text(note)),
    ]);
  }

  Map<String, double> _sliderScope(Map<String, Object?> root) {
    final sliders = _items(root['sliders']);
    final scope = <String, double>{};
    for (var i = 0; i < sliders.length; i++) {
      final s = sliders[i];
      final id = '${s['id'] ?? 'v$i'}';
      final min = (s['min'] as num?)?.toDouble() ?? 0;
      scope[id] = (_values[id] as num?)?.toDouble() ??
          (s['value'] as num?)?.toDouble() ??
          min;
    }
    return scope;
  }

  Widget _function(Map<String, Object?> root) {
    final rawFormula =
        '${root['formula'] ?? root['expression'] ?? root['expr'] ?? ''}'.trim();
    final hasSliders = _items(root['sliders']).isNotEmpty ||
        _items(root['readouts']).isNotEmpty;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (rawFormula.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text(rawFormula,
              style: Theme.of(context)
                  .textTheme
                  .titleSmall
                  ?.copyWith(fontFamily: 'monospace')),
        ),
      if (hasSliders) _calculator(root),
      _previewable(
        mozeT(context, 'Function plot', '函数图像'),
        IuiFunctionPlot(root: root, params: _sliderScope(root)),
      ),
    ]);
  }

  Widget _formula(Map<String, Object?> root) {
    final kind = '${root['kind'] ?? ''}'.toLowerCase();
    var formula =
        '${root['formula'] ?? root['expression'] ?? root['text'] ?? ''}'.trim();
    if (formula.isEmpty && kind == 'math-explorer') {
      formula = r'z^n = r^n(\cos(n\theta) + i\sin(n\theta))';
    }
    if (formula.isNotEmpty &&
        !formula.startsWith(r'$$') &&
        !formula.startsWith(r'\[')) {
      formula = '\$\$\n$formula\n\$\$';
    }
    final steps = _items(root['steps']);
    final hasCalculator = _items(root['sliders']).isNotEmpty ||
        _items(root['readouts']).isNotEmpty;
    final isComplexPolar = root['plot'] is Map &&
        '${(root['plot'] as Map)['mode'] ?? ''}' == 'complex-polar';
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (formula.isNotEmpty) _markdown(data: formula),
      if (hasCalculator) _calculator(root),
      if (isComplexPolar)
        _complexPlot(root, Map<String, Object?>.from(root['plot'] as Map))
      else if (hasPlottableFunctionSpec(root))
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: _previewable(
            mozeT(context, 'Function plot', '函数图像'),
            IuiFunctionPlot(root: root, params: _sliderScope(root)),
          ),
        ),
      for (final step in steps)
        Padding(
            padding: const EdgeInsets.only(top: 6),
            child:
                _markdown(data: '${step['text'] ?? step['label'] ?? ''}')),
    ]);
  }

  Widget _complexPlot(Map<String, Object?> root, Map<String, Object?> plot) {
    final sliders = _items(root['sliders']);
    double valueOf(String key, double fallback) {
      final item = sliders.firstWhere(
        (entry) => '${entry['id'] ?? ''}' == key,
        orElse: () => const {},
      );
      return (_values[key] as num?)?.toDouble() ??
          (item['value'] as num?)?.toDouble() ??
          fallback;
    }

    final radius = valueOf('${plot['r'] ?? 'r'}', 1);
    final thetaName = '${plot['theta'] ?? 'theta'}';
    final thetaItem = sliders.firstWhere(
      (entry) => '${entry['id'] ?? ''}' == thetaName,
      orElse: () => const {},
    );
    var theta = valueOf(thetaName, 0);
    if ('${thetaItem['unit'] ?? ''}'.toLowerCase() == 'deg') {
      theta *= math.pi / 180;
    }
    final power = valueOf('${plot['n'] ?? 'n'}', 1);
    final endAngle = theta * power;
    final resultRadius = math.pow(radius.abs(), power).toDouble();
    final maxRadius = math.max(1.0, resultRadius);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const SizedBox(height: 8),
      SizedBox(
        height: 180,
        width: double.infinity,
        child: CustomPaint(
          painter: _ComplexPlotPainter(
            start: Offset(radius * math.cos(theta), radius * math.sin(theta)),
            end: Offset(resultRadius * math.cos(endAngle),
                resultRadius * math.sin(endAngle)),
            maxRadius: maxRadius,
            startColor: Theme.of(context).colorScheme.onSurfaceVariant,
            endColor: Theme.of(context).colorScheme.primary,
            axisColor: Theme.of(context).colorScheme.outlineVariant,
          ),
        ),
      ),
      Wrap(spacing: 16, children: [
        _plotLegend(context, mozeT(context, 'z', 'z'),
            Theme.of(context).colorScheme.onSurfaceVariant),
        _plotLegend(context, mozeT(context, 'z to the power of n', 'z 的 n 次方'),
            Theme.of(context).colorScheme.primary),
      ]),
    ]);
  }

  Widget _plotLegend(BuildContext context, String label, Color color) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          AppIcon(Icons.circle, size: 8, color: color),
          const SizedBox(width: 5),
          Text(label, style: Theme.of(context).textTheme.labelSmall),
        ],
      );

  Widget _facts(Map<String, Object?> root, String kind) {
    final rows = <Widget>[];
    for (final key in [
      'location',
      'temp',
      'condition',
      'total',
      'totalLabel',
      'change',
      'currency'
    ]) {
      final value = '${root[key] ?? ''}';
      if (value.isNotEmpty)
        rows.add(_fact(key[0].toUpperCase() + key.substring(1),
            double.tryParse(value), ''));
    }
    for (final key in ['items', 'matches', 'products', 'restaurants']) {
      for (final item in _items(root[key])) {
        final title = '${item['label'] ?? item['name'] ?? item['home'] ?? ''}';
        final value =
            '${item['value'] ?? item['price'] ?? item['rating'] ?? ''}';
        rows.add(ElasticPress(
            child: ElasticPress(
                child: ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text(title),
                    subtitle: Text(
                        '${item['sub'] ?? item['cuisine'] ?? item['status'] ?? ''}'),
                    trailing: Text(value)))));
      }
    }
    return Column(children: rows.isEmpty ? [Text(kind)] : rows);
  }

  Widget _code(Map<String, Object?> root) =>
      Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if ('${root['lang'] ?? ''}'.isNotEmpty)
          Text('${root['lang']}',
              style: Theme.of(context).textTheme.labelSmall),
        MozeSelectableText('${root['code'] ?? ''}',
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                fontFamily: 'monospace',
                backgroundColor:
                    Theme.of(context).colorScheme.surfaceContainerHighest)),
      ]);

  Widget _diagram(Map<String, Object?> root) {
    final nodes = _items(root['nodes']);
    final scheme = Theme.of(context).colorScheme;
    if (nodes.isEmpty) return _fallbackText(root);
    return SingleChildScrollView(
      scrollDirection: Axis.vertical,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        for (var i = 0; i < nodes.length; i++)
          Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (i > 0)
              Center(
                  child: AppIcon(Icons.south, size: 20, color: scheme.primary)),
            Container(
              margin: const EdgeInsets.symmetric(vertical: 3),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                  color: scheme.surfaceContainerHigh,
                  borderRadius: const BorderRadius.all(Radius.circular(14))),
              child:
                  Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: AppIcon(Icons.circle_outlined,
                        size: 18, color: scheme.primary)),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                            '${nodes[i]['label'] ?? nodes[i]['title'] ?? nodes[i]['name'] ?? ''}',
                            style: Theme.of(context).textTheme.titleSmall),
                        if ('${nodes[i]['detail'] ?? nodes[i]['description'] ?? ''}'
                            .trim()
                            .isNotEmpty)
                          Padding(
                              padding: const EdgeInsets.only(top: 2),
                              child: Text(
                                  '${nodes[i]['detail'] ?? nodes[i]['description']}',
                                  style:
                                      Theme.of(context).textTheme.bodySmall)),
                      ]),
                ),
              ]),
            ),
          ]),
      ]),
    );
  }

  bool get _canInlineHtml {
    if (widget.inlineHtmlPreview != null) return widget.inlineHtmlPreview!;
    if (!FlutterIuiCard.defaultInlineHtmlPreview) return false;
    final bindingName = WidgetsBinding.instance.runtimeType.toString();
    return defaultTargetPlatform == TargetPlatform.android &&
        !bindingName.contains('Test');
  }

  Widget _htmlNotice(Map<String, Object?> root) {
    if (widget.pairedPhone) {
      return Text(mozeT(context, 'Preview HTML on your phone.', '请在手机上预览 HTML。'));
    }
    final html = '${root['html'] ?? root['content'] ?? ''}'.trim();
    final summary =
        '${root['summary'] ?? root['caption'] ?? ''}'.trim().isNotEmpty
            ? '${root['summary'] ?? root['caption']}'.trim()
            : _plainHtml(html);
    if (html.isEmpty) {
      return Text(
          mozeT(context, 'This HTML card has no content.', '这个 HTML 卡片没有内容。'));
    }
    final scheme = Theme.of(context).colorScheme;
    final rawH = (root['height'] as num?)?.toDouble();
    final frameHeight =
        rawH != null && rawH > 0 ? rawH.clamp(180.0, 420.0) : 260.0;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (summary.isNotEmpty)
        Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(summary,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context)
                    .textTheme
                    .bodySmall
                    ?.copyWith(color: scheme.onSurfaceVariant))),
      if (_canInlineHtml) ...[
        const SizedBox(height: 8),
        ClipRRect(
          borderRadius: const BorderRadius.all(Radius.circular(16)),
          child: Container(
            decoration: BoxDecoration(
              color: scheme.surfaceContainerLowest,
              border: Border.all(
                  color: scheme.outlineVariant.withValues(alpha: .55)),
              borderRadius: const BorderRadius.all(Radius.circular(16)),
            ),
            child: Column(
              children: [
                InkWell(
                  onTap: () => setState(
                      () => _inlineHtmlExpanded = !_inlineHtmlExpanded),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 6, 8, 6),
                    child: Row(children: [
                      AppIcon(Icons.web_asset, size: 15, color: scheme.primary),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          _inlineHtmlExpanded
                              ? mozeT(context, 'Interactive preview', '内嵌交互预览')
                              : mozeT(
                                  context,
                                  'Preview collapsed · Tap to expand',
                                  '预览已收起 · 点击展开'),
                          style: Theme.of(context).textTheme.labelMedium,
                        ),
                      ),
                      AppIcon(
                        _inlineHtmlExpanded
                            ? Icons.expand_less
                            : Icons.expand_more,
                        size: 18,
                        color: scheme.onSurfaceVariant,
                      ),
                    ]),
                  ),
                ),
                if (_inlineHtmlExpanded)
                  SizedBox(
                    height: frameHeight,
                    width: double.infinity,
                    child: defaultTargetPlatform == TargetPlatform.macOS
                        ? AppKitView(
                            viewType: 'moze/app-frame',
                            creationParams: {
                              'html': html,
                              'height': frameHeight.round(),
                            },
                            creationParamsCodec: const StandardMessageCodec(),
                          )
                        : defaultTargetPlatform == TargetPlatform.android
                            ? AndroidView(
                                viewType: 'moze/app-frame',
                                creationParams: {
                                  'html': html,
                                  'height': frameHeight.round(),
                                },
                                creationParamsCodec:
                                    const StandardMessageCodec(),
                              )
                            : Center(
                                child: Text(
                                  mozeT(context, 'Tap Open interactive view below.',
                                      '请点击下方“打开交互视图”。'),
                                  style: Theme.of(context).textTheme.bodySmall,
                                ),
                              ),
                  ),
              ],
            ),
          ),
        ),
      ],
      const SizedBox(height: 10),
      Wrap(spacing: 8, runSpacing: 6, children: [
        ElasticPress(
            child: FilledButton.tonalIcon(
                key: const ValueKey('iui-html-open'),
                onPressed: () => unawaited(_openIuiHtml(root, split: false)),
                icon: const AppIcon(Icons.open_in_full, size: 16),
                label:
                    Text(mozeT(context, 'Open interactive view', '打开交互视图')))),
        ElasticPress(
            child: OutlinedButton.icon(
                key: const ValueKey('iui-html-split'),
                onPressed: () => unawaited(_openIuiHtml(root, split: true)),
                icon: const AppIcon(Icons.vertical_split_outlined, size: 16),
                label: Text(mozeT(context, 'Open in split', '在分屏打开')))),
        ElasticPress(
            child: TextButton.icon(
                key: const ValueKey('iui-html-copy'),
                onPressed: () {
                  unawaited(Clipboard.setData(ClipboardData(text: html)));
                  ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
                      content: Text(mozeT(context, 'HTML copied', '已复制 HTML')),
                      duration: const Duration(seconds: 2)));
                },
                icon: const AppIcon(Icons.copy, size: 16),
                label: Text(mozeT(context, 'Copy HTML', '复制 HTML')))),
      ]),
    ]);
  }

  Future<void> _openIuiHtml(Map<String, Object?> root,
      {required bool split}) async {
    final html = '${root['html'] ?? root['content'] ?? ''}'.trim();
    if (html.isEmpty) return;
    final title = '${root['title'] ?? ''}'.trim().isEmpty
        ? mozeT(context, 'Interactive HTML', '交互式 HTML')
        : '${root['title']}';
    if (widget.onOpenHtml != null) {
      await widget.onOpenHtml!(title, html, split);
      return;
    }
    try {
      final opened = await mozeFrontendChannel.invokeMethod<bool>('openIuiHtml', {
        'title': title,
        'html': html,
        'split': split,
      });
      if (!mounted) return;
      if (opened == false) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
            content: Text(mozeT(
                context,
                'Could not open the split view. Try the full preview.',
                '无法打开分屏预览，请改用交互视图。'))));
      }
    } on MissingPluginException {
      if (mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
            content: Text(mozeT(context, 'This build cannot preview HTML yet.',
                '这个版本暂不支持预览 HTML。'))));
      }
    } on PlatformException catch (error) {
      if (mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
            content: Text(error.message ??
                mozeT(context, 'Could not open this HTML card.',
                    '无法打开这个 HTML 卡片。'))));
      }
    }
  }

  /// True when [root] is a widget tree (its own `type` is a container node)
  /// rather than an IUI card spec with a `kind`.
  bool _isWidgetTree(Map<String, Object?> root) => const {
        'Card',
        'Col',
        'Box',
        'Row',
        'Form',
        'ListView',
        'Text',
        'Title',
        'Caption',
        'Markdown',
        'Label',
        'Button',
        'Input',
      }.contains('${root['type'] ?? ''}');

  /// Text a card falls back to when its structured payload is empty.
  Widget _fallbackText(Map<String, Object?> root) {
    final text =
        '${root['fallback_text'] ?? root['text'] ?? root['body'] ?? ''}';
    if (text.trim().isEmpty) return const SizedBox.shrink();
    return _markdown(data: text);
  }

  List<Widget> _gallery(Map<String, Object?> root) {
    final items = _items(root['items']);
    if (items.isEmpty) return [_fallbackText(root)];
    return [
      for (final item in items)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(
                  child: Text('${item['title'] ?? item['label'] ?? ''}',
                      style: Theme.of(context).textTheme.bodyLarge)),
              if ('${item['tag'] ?? ''}'.trim().isNotEmpty)
                Padding(
                    padding: const EdgeInsets.only(left: 8),
                    child: Text('${item['tag']}',
                        style: Theme.of(context).textTheme.labelSmall?.copyWith(
                            color: Theme.of(context).colorScheme.primary))),
            ]),
            if ('${item['subtitle'] ?? ''}'.trim().isNotEmpty)
              Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text('${item['subtitle']}',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color:
                              Theme.of(context).colorScheme.onSurfaceVariant))),
          ]),
        ),
    ];
  }

  Widget _map(Map<String, Object?> root) {
    final markers = _items(root['markers']);
    if (markers.isEmpty) return _fallbackText(root);
    final scheme = Theme.of(context).colorScheme;
    final points = <({double x, double y, int index})>[];
    for (var i = 0; i < markers.length; i++) {
      final x = (markers[i]['x'] as num?)?.toDouble();
      final y = (markers[i]['y'] as num?)?.toDouble();
      if (x != null && y != null) points.add((x: x, y: y, index: i));
    }
    Widget canvas = const SizedBox.shrink();
    if (points.isNotEmpty) {
      final minX = points.map((p) => p.x).reduce(math.min);
      final maxX = points.map((p) => p.x).reduce(math.max);
      final minY = points.map((p) => p.y).reduce(math.min);
      final maxY = points.map((p) => p.y).reduce(math.max);
      canvas = AspectRatio(
        aspectRatio: 1.65,
        child: Container(
          decoration: BoxDecoration(
              color: scheme.surfaceContainerHigh,
              borderRadius: const BorderRadius.all(Radius.circular(16))),
          child: LayoutBuilder(builder: (context, constraints) {
            const pad = 22.0;
            return Stack(children: [
              for (final point in points)
                Positioned(
                  left: pad +
                      ((point.x - minX) / (maxX == minX ? 1 : maxX - minX)) *
                          math.max(1.0, constraints.maxWidth - pad * 2),
                  top: pad +
                      ((point.y - minY) / (maxY == minY ? 1 : maxY - minY)) *
                          math.max(1.0, constraints.maxHeight - pad * 2),
                  child: Tooltip(
                    message:
                        '${markers[point.index]['label'] ?? markers[point.index]['title'] ?? ''}',
                    child: Container(
                      width: 22,
                      height: 22,
                      decoration: BoxDecoration(
                          color: scheme.primary,
                          shape: BoxShape.circle,
                          border: Border.all(color: scheme.surface, width: 2)),
                      alignment: Alignment.center,
                      child: Text('${point.index + 1}',
                          style: TextStyle(
                              fontSize: 10,
                              color: scheme.onPrimary,
                              fontWeight: FontWeight.w700)),
                    ),
                  ),
                ),
            ]);
          }),
        ),
      );
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (points.isNotEmpty) ...[
        canvas,
        const SizedBox(height: 10),
      ],
      for (var i = 0; i < markers.length; i++)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Container(
              width: 20,
              height: 20,
              margin: const EdgeInsets.only(top: 1),
              decoration:
                  BoxDecoration(color: scheme.primary, shape: BoxShape.circle),
              alignment: Alignment.center,
              child: Text('${i + 1}',
                  style: TextStyle(
                      fontSize: 10,
                      color: scheme.onPrimary,
                      fontWeight: FontWeight.w700)),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('${markers[i]['label'] ?? markers[i]['title'] ?? ''}',
                        style: Theme.of(context).textTheme.bodyMedium),
                    if ('${markers[i]['detail'] ?? markers[i]['subtitle'] ?? ''}'
                        .trim()
                        .isNotEmpty)
                      Text('${markers[i]['detail'] ?? markers[i]['subtitle']}',
                          style: Theme.of(context)
                              .textTheme
                              .bodySmall
                              ?.copyWith(color: scheme.onSurfaceVariant)),
                  ]),
            ),
          ]),
        ),
    ]);
  }

  List<Widget> _writing(Map<String, Object?> root) {
    final body = '${root['body'] ?? root['text'] ?? ''}';
    return [
      if (body.trim().isEmpty)
        _fallbackText(root)
      else
        _markdown(data: body),
      Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
            onPressed: () {
              unawaited(Clipboard.setData(ClipboardData(text: body)));
              ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
                  content: Text(mozeT(context, 'Copied', '已复制')),
                  duration: const Duration(seconds: 2)));
            },
            icon: const AppIcon(Icons.copy, size: 18),
            label: Text(mozeT(context, 'Copy text', '复制正文'))),
      ),
    ];
  }

  /// Unknown IUI kinds used to render nothing at all; show the fallback prose
  /// when the server supplied one, otherwise a disclosure with the raw payload
  /// (the same escape hatch the native renderer uses).
  Widget _unknownKind(Map<String, Object?> root) {
    final fallback = '${root['fallback_text'] ?? root['text'] ?? ''}';
    if (fallback.trim().isNotEmpty) return _markdown(data: fallback);
    final children = _items(root['children']);
    if (children.isNotEmpty) {
      return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [for (final child in children) _node(child)]);
    }
    final genericRows = _items(root['items']).isNotEmpty
        ? _items(root['items'])
        : _items(root['cards']).isNotEmpty
            ? _items(root['cards'])
            : _items(root['fields']).isNotEmpty
                ? _items(root['fields'])
                : _items(root['steps']);
    if (genericRows.isNotEmpty) {
      return _statusCard({'items': [
        for (final row in genericRows)
          {
            'label': '${row['label'] ?? row['title'] ?? row['q'] ?? row['name'] ?? ''}',
            'value': '${row['value'] ?? row['a'] ?? row['status'] ?? ''}',
            'detail': '${row['detail'] ?? row['subtitle'] ?? row['text'] ?? row['body'] ?? ''}',
            'state': '${row['state'] ?? row['tone'] ?? 'info'}',
          }
      ]});
    }
    final kind = '${root['kind'] ?? root['type'] ?? '?'}';
    final pretty = const JsonEncoder.withIndent('  ').convert(root);
    return ExpansionTile(
      dense: true,
      tilePadding: EdgeInsets.zero,
      childrenPadding: EdgeInsets.zero,
      leading: const AppIcon(Icons.widgets_outlined, size: 20),
      title: Text(mozeT(
          context, 'Card type not supported yet: $kind', '暂不支持的卡片类型：$kind')),
      subtitle: Text(mozeT(context, 'Show raw data', '查看原始数据'),
          style: Theme.of(context).textTheme.labelSmall),
      children: [
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(12)),
          child: MozeSelectableText(pretty,
              style: Theme.of(context)
                  .textTheme
                  .bodySmall
                  ?.copyWith(fontFamily: 'monospace')),
        ),
        Align(
          alignment: Alignment.centerRight,
          child: Padding(
            padding: const EdgeInsets.all(6),
            child: TextButton.icon(
              key: const ValueKey('iui-unknown-retry-copy'),
              onPressed: () {
                unawaited(Clipboard.setData(ClipboardData(text: pretty)));
                ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
                    content: Text(mozeT(context, 'Copied raw card', '已复制原始内容')),
                    duration: const Duration(seconds: 2)));
              },
              icon: const AppIcon(Icons.copy, size: 16),
              label: Text(mozeT(context, 'Retry copy', '重试复制')),
            ),
          ),
        ),
      ],
    );
  }

  Widget _node(Map<String, Object?> node, {String? settled}) {
    final type = '${node['type'] ?? ''}';
    final children = _items(node['children']);
    switch (type) {
      case 'Card':
      case 'Col':
      case 'Box':
      case 'Form':
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if ('${node['title'] ?? ''}'.isNotEmpty)
            Text('${node['title']}',
                style: Theme.of(context).textTheme.titleSmall),
          if ('${node['caption'] ?? ''}'.isNotEmpty) Text('${node['caption']}'),
          for (var i = 0; i < children.length; i++)
            _node(children[i], settled: settled),
          if (!widget.previewOnly && type == 'Form' &&
              node['onSubmitAction'] != null &&
              settled == null)
            ElasticPress(
                child: ElasticPress(
                    child: FilledButton(
                        onPressed: () => _press('${node['id'] ?? 'submit'}'),
                        child: Text(mozeT(context, 'Submit', '提交'))))),
          if (!widget.previewOnly && type == 'Card' && settled == null && node['confirm'] is Map)
            ElasticPress(
                child: ElasticPress(
                    child: FilledButton(
                        onPressed: () => _press('confirm'),
                        child: Text(
                            '${(node['confirm'] as Map)['label'] ?? 'Continue'}')))),
          if (!widget.previewOnly && type == 'Card' && settled == null && node['cancel'] is Map)
            ElasticPress(
                child: ElasticPress(
                    child: TextButton(
                        onPressed: () => _press('cancel'),
                        child: Text(
                            '${(node['cancel'] as Map)['label'] ?? 'Cancel'}')))),
        ]);
      case 'Row':
        return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          for (final child in children)
            Expanded(child: _node(child, settled: settled))
        ]);
      case 'ListView':
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if ('${node['title'] ?? ''}'.isNotEmpty)
            Text('${node['title']}',
                style: Theme.of(context).textTheme.titleSmall),
          for (final item in children)
            ElasticPress(
                child: ElasticPress(
                    child: ListTile(
                        dense: true,
                        title: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if ('${item['title'] ?? item['label'] ?? ''}'
                                  .isNotEmpty)
                                Text('${item['title'] ?? item['label']}'),
                              for (final child in _items(item['children']))
                                _node(child, settled: settled),
                            ]),
                        onTap: settled == null && item['id'] != null
                            ? () {
                                final name = '${node['name'] ?? ''}';
                                if (name.isNotEmpty && item['value'] != null)
                                  _values[name] = item['value'];
                                unawaited(_press('${item['id']}'));
                              }
                            : null))),
        ]);
      case 'Text':
      case 'Title':
      case 'Caption':
      case 'Markdown':
      case 'Label':
        return Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: _markdown(
                data:
                    '${node['text'] ?? node['content'] ?? node['label'] ?? ''}'));
      case 'Button':
        if (widget.previewOnly) {
          return Text('${node['label'] ?? node['title'] ?? ''}');
        }
        final action = node['onClickAction'];
        final isUrl = action is Map && action['type'] == 'open_url';
        return Padding(
            padding: const EdgeInsets.only(top: 4),
            child: ElasticPress(
                child: FilledButton.tonal(
                    onPressed: settled == null
                        ? () {
                            if (!widget.pairedPhone && isUrl && action['payload'] is Map) {
                              unawaited(mozeFrontendChannel.invokeMethod<void>(
                                  'openExternalUrl',
                                  {'url': (action['payload'] as Map)['url']}));
                            } else {
                              unawaited(_press('${node['id'] ?? ''}'));
                            }
                          }
                        : null,
                    child: Text(
                        '${node['label'] ?? node['title'] ?? 'Continue'}'))));
      case 'Input':
      case 'Textarea':
      case 'Select':
        return _field(node, 0);
      case 'Checkbox':
        final id = '${node['name'] ?? node['id'] ?? 'check'}';
        return ElasticPress(
            child: ElasticPress(
                child: CheckboxListTile(
                    value: _values[id] as bool? ?? node['value'] == true,
                    title: Text('${node['label'] ?? ''}'),
                    onChanged: (value) =>
                        setState(() => _values[id] = value ?? false))));
      case 'RadioGroup':
        final id = '${node['name'] ?? node['id'] ?? 'radio'}';
        final options = node['options'] is List
            ? (node['options'] as List)
                .map((e) => e is Map ? '${e['label'] ?? e['value']}' : '$e')
                .toList()
            : <String>[];
        return Wrap(spacing: 6, children: [
          for (final option in options)
            ElasticPress(
                child: ElasticPress(
                    child: ChoiceChip(
              label: Text(option),
              selected: _values[id] == option,
              onSelected: (selected) =>
                  setState(() => _values[id] = selected ? option : _values[id]),
            )))
        ]);
      case 'DatePicker':
        final id = '${node['name'] ?? node['id'] ?? 'date'}';
        if (widget.pairedPhone) {
          return _field({...node, 'type': 'text', 'id': id}, 0);
        }
        return ElasticPress(
            child: ElasticPress(
                child: ListTile(
                    dense: true,
                    title: Text(
                        '${node['label'] ?? mozeT(context, 'Date', '日期')}'),
                    subtitle: Text('${_values[id] ?? node['value'] ?? ''}'),
                    trailing: const AppIcon(Icons.calendar_today_outlined),
                    onTap: () async {
                      final picked = await showDatePicker(
                          context: context,
                          firstDate: DateTime(1900),
                          lastDate: DateTime(2200),
                          initialDate:
                              DateTime.tryParse('${node['value'] ?? ''}') ??
                                  DateTime.now());
                      if (picked != null)
                        setState(() => _values[id] =
                            picked.toIso8601String().split('T').first);
                    })));
      case 'TimePicker':
        final id = '${node['name'] ?? node['id'] ?? 'time'}';
        if (widget.pairedPhone) {
          return _field({...node, 'type': 'text', 'id': id}, 0);
        }
        return ElasticPress(
            child: ElasticPress(
                child: ListTile(
                    dense: true,
                    title: Text(
                        '${node['label'] ?? mozeT(context, 'Time', '时间')}'),
                    subtitle: Text('${_values[id] ?? node['value'] ?? ''}'),
                    trailing: const AppIcon(Icons.schedule_outlined),
                    onTap: () async {
                      final picked = await showTimePicker(
                          context: context,
                          initialTime: const TimeOfDay(hour: 9, minute: 0));
                      if (picked != null)
                        setState(() => _values[id] = picked.format(context));
                    })));
      case 'DayPicker':
        final id = '${node['name'] ?? node['id'] ?? 'day'}';
        final days = (node['days'] as List?)?.map((e) => '$e').toList() ??
            const ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
        return Wrap(spacing: 4, children: [
          for (final day in days)
            ElasticPress(
                child: ElasticPress(
                    child: FilterChip(
                        label: Text(day),
                        selected:
                            (_values[id] as List? ?? const []).contains(day),
                        onSelected: (selected) {
                          final next = List<String>.from(
                              _values[id] as List? ?? const []);
                          if (selected) {
                            next.add(day);
                          } else {
                            next.remove(day);
                          }
                          setState(() => _values[id] = next);
                        })))
        ]);
      case 'Chart':
        return _chart(node);
      case 'Divider':
        return const Divider();
      case 'Spacer':
        return const SizedBox(height: 8);
      case 'Badge':
        return Chip(label: Text('${node['label'] ?? ''}'));
      case 'Progress':
        return LinearProgressIndicator(
            value: (node['value'] as num?)?.toDouble());
      default:
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          for (final child in children) _node(child, settled: settled)
        ]);
    }
  }
}

class _ComplexPlotPainter extends CustomPainter {
  const _ComplexPlotPainter({
    required this.start,
    required this.end,
    required this.maxRadius,
    required this.startColor,
    required this.endColor,
    required this.axisColor,
  });
  final Offset start;
  final Offset end;
  final double maxRadius;
  final Color startColor;
  final Color endColor;
  final Color axisColor;

  @override
  void paint(Canvas canvas, Size size) {
    final origin = Offset(size.width / 2, size.height / 2);
    final scale = (size.height * .38 / maxRadius).clamp(1.0, 120.0);
    final axis = Paint()
      ..color = axisColor
      ..strokeWidth = 1;
    canvas.drawLine(
        Offset(12, origin.dy), Offset(size.width - 12, origin.dy), axis);
    canvas.drawLine(
        Offset(origin.dx, 8), Offset(origin.dx, size.height - 8), axis);
    canvas.drawCircle(
        origin, size.height * .27, axis..style = PaintingStyle.stroke);
    _arrow(canvas, origin, start, scale, startColor);
    _arrow(canvas, origin, end, scale, endColor);
  }

  void _arrow(
      Canvas canvas, Offset origin, Offset vector, double scale, Color color) {
    final point =
        Offset(origin.dx + vector.dx * scale, origin.dy - vector.dy * scale);
    final paint = Paint()
      ..color = color
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(origin, point, paint);
    canvas.drawCircle(point, 4, Paint()..color = color);
  }

  @override
  bool shouldRepaint(covariant _ComplexPlotPainter old) =>
      old.start != start ||
      old.end != end ||
      old.maxRadius != maxRadius ||
      old.startColor != startColor ||
      old.endColor != endColor ||
      old.axisColor != axisColor;
}

class _IuiChartPainter extends CustomPainter {
  const _IuiChartPainter({
    required this.series,
    required this.axisColor,
  });
  final List<({String name, String type, List<double> values, Color color})>
      series;
  final Color axisColor;

  @override
  void paint(Canvas canvas, Size size) {
    final active = series.where((item) => item.values.isNotEmpty).toList();
    if (active.isEmpty) return;
    const left = 8.0;
    const top = 8.0;
    const bottom = 30.0;
    const right = 8.0;
    final plot =
        Rect.fromLTRB(left, top, size.width - right, size.height - bottom);
    final count = active.map((item) => item.values.length).reduce(math.max);
    if (count == 0) return;
    final all = active.expand((item) => item.values);
    final minValue = math.min(0.0, all.reduce(math.min));
    final maxValue = math.max(1.0, all.reduce(math.max));
    final range = math.max(1e-9, maxValue - minValue);
    final zeroY = plot.bottom - ((0 - minValue) / range) * plot.height;
    final axis = Paint()
      ..color = axisColor
      ..strokeWidth = 1;
    for (var row = 0; row < 4; row++) {
      final y = plot.top + plot.height * row / 3;
      canvas.drawLine(Offset(plot.left, y), Offset(plot.right, y), axis);
    }
    final slot = plot.width / count;
    for (var s = 0; s < active.length; s++) {
      final item = active[s];
      final points = <Offset>[];
      for (var i = 0; i < item.values.length; i++) {
        final value = item.values[i];
        final y = plot.bottom - ((value - minValue) / range) * plot.height;
        final x = plot.left + slot * (i + .5);
        points.add(Offset(x, y));
        final type = item.type.toLowerCase();
        if (type == 'line' || type == 'scatter' || type == 'point') continue;
        final barWidth = math.max(2.0, slot * .72 / active.length);
        final barX =
            x + (s - (active.length - 1) / 2) * barWidth - barWidth / 2;
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTRB(barX, math.min(y, zeroY), barX + barWidth * .88,
                math.max(y, zeroY)),
            const Radius.circular(4),
          ),
          Paint()..color = item.color,
        );
      }
      if (item.type.toLowerCase() == 'line' && points.length > 1) {
        final path = Path()..moveTo(points.first.dx, points.first.dy);
        for (final point in points.skip(1)) {
          path.lineTo(point.dx, point.dy);
        }
        canvas.drawPath(
            path,
            Paint()
              ..color = item.color
              ..strokeWidth = 2.5
              ..style = PaintingStyle.stroke);
      }
      if (item.type.toLowerCase() == 'scatter' ||
          item.type.toLowerCase() == 'point') {
        for (final point in points) {
          canvas.drawCircle(point, 4, Paint()..color = item.color);
        }
      } else if (item.type.toLowerCase() == 'line') {
        for (final point in points) {
          canvas.drawCircle(point, 3.5, Paint()..color = item.color);
        }
      }
    }
  }

  @override
  bool shouldRepaint(covariant _IuiChartPainter old) =>
      old.series != series || old.axisColor != axisColor;
}

class IuiStreamingPlaceholder extends StatelessWidget {
  const IuiStreamingPlaceholder({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Container(
        key: const ValueKey('iui-streaming-placeholder'),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
            color: scheme.surfaceContainerLow,
            borderRadius: const BorderRadius.all(Radius.circular(14))),
        child: Row(children: [
          const SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2)),
          const SizedBox(width: 10),
          Expanded(
              child: Text(
                  mozeT(
                      context, 'Generating an interactive card…', '正在生成交互卡片…'),
                  style: Theme.of(context).textTheme.bodySmall)),
        ]),
      ),
    );
  }
}

class IuiBrokenCard extends StatelessWidget {
  const IuiBrokenCard({required this.raw, super.key});

  final String raw;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 4),
      color: scheme.errorContainer.withValues(alpha: .25),
      child: ExpansionTile(
        dense: true,
        leading: AppIcon(Icons.broken_image_outlined, color: scheme.error),
        title: Text(
            mozeT(context, 'Could not read this interactive card', '交互卡片无法解析')),
        subtitle: Text(mozeT(context, 'Show raw content', '查看原始内容'),
            style: Theme.of(context).textTheme.labelSmall),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
            child: MozeSelectableText(raw,
                style: Theme.of(context)
                    .textTheme
                    .bodySmall
                    ?.copyWith(fontFamily: 'monospace')),
          ),
          Align(
            alignment: Alignment.centerRight,
            child: Padding(
              padding: const EdgeInsets.only(right: 8, bottom: 8),
              child: TextButton.icon(
                onPressed: () {
                  unawaited(Clipboard.setData(ClipboardData(text: raw)));
                  ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
                      content:
                          Text(mozeT(context, 'Copied raw card', '已复制原始内容')),
                      duration: const Duration(seconds: 2)));
                },
                icon: const AppIcon(Icons.copy, size: 16),
                label: Text(mozeT(context, 'Retry copy', '重试复制')),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

String _plainHtml(String html, [int limit = 220]) {
  final text = html
      .replaceAll(
          RegExp(r'<(script|style)[^>]*>.*?</\1>',
              caseSensitive: false, multiLine: true, dotAll: true),
          ' ')
      .replaceAll(RegExp(r'<[^>]+>'), ' ')
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&amp;', '&')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  if (text.length <= limit) return text;
  return '${text.substring(0, limit).trimRight()}…';
}

double _snapSliderValue(double raw, double min, double max, double? step) {
  final clamped = raw.clamp(min, max > min ? max : min).toDouble();
  if (step == null || step <= 0) return clamped;
  final snapped = min + ((clamped - min) / step).round() * step;
  return snapped.clamp(min, max).toDouble();
}
