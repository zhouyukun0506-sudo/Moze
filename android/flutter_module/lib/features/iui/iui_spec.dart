import 'dart:convert';

import '../../iui_math_plot.dart';
import '../../core/moze_diagnostics_log.dart';

/// Parsed segment from a chat message containing optional `intelligence-ui`
/// or `html` blocks alongside normal markdown prose.
sealed class IuiMessageSegment {
  const IuiMessageSegment();
}

final class IuiMarkdownSegment extends IuiMessageSegment {
  const IuiMarkdownSegment(this.text);
  final String text;
}

final class IuiSpecSegment extends IuiMessageSegment {
  const IuiSpecSegment({
    required this.slot,
    required this.raw,
    required this.spec,
    this.isHtmlFence = false,
  });

  final int slot;
  final String raw;
  final Map<String, Object?> spec;
  final bool isHtmlFence;
}

final class IuiStreamingSegment extends IuiMessageSegment {
  const IuiStreamingSegment();
}

final class IuiBrokenSegment extends IuiMessageSegment {
  const IuiBrokenSegment(this.raw);
  final String raw;
}

final RegExp _fenceDelimiter =
    RegExp(r'^ {0,3}(`{3,}|~{3,})([^\r\n]*)\r?$', multiLine: true);
final RegExp _iuiFenceLang = RegExp(r'^intelligence-ui\b', caseSensitive: false);
final RegExp _htmlFenceLang = RegExp(r'^html?\b', caseSensitive: false);
final RegExp _rawHtmlDoc = RegExp(
  r'(<!doctype\s+html\b[\s\S]*?<\/html>)|(<html\b[\s\S]*?<\/html>)',
  caseSensitive: false,
);
final RegExp _htmlTagStart = RegExp(r'<html[\s>]', caseSensitive: false);

/// Quick pre-check before splitting message text into markdown + rich widgets.
bool hasRichIuiContent(String text) {
  if (!text.contains('```') && !text.contains('~~~') && !text.contains('<')) {
    return false;
  }
  final lower = text.toLowerCase();
  return lower.contains('intelligence-ui') ||
      lower.contains('```html') ||
      lower.contains('~~~html') ||
      lower.contains('```htm') ||
      lower.contains('<!doctype html') ||
      _htmlTagStart.hasMatch(text);
}

/// True while a streaming message has opened an `intelligence-ui` or `html`
/// fence outside any outer code fence and has not closed it yet.
bool hasUnclosedIuiFence(String text) {
  if (!hasRichIuiContent(text)) return false;
  return parseIuiMessageBlocks(text, isStreaming: true)
      .any((segment) => segment is IuiStreamingSegment);
}

/// Extracts `<title>` text from an HTML snippet when present.
String? extractIuiHtmlTitle(String html) {
  final m = RegExp(r'<title[^>]*>([\s\S]*?)<\/title>', caseSensitive: false)
      .firstMatch(html);
  final raw = m?.group(1)?.replaceAll(RegExp(r'\s+'), ' ').trim();
  return (raw == null || raw.isEmpty) ? null : raw;
}

/// Recovers a JSON map or HTML widget payload from a fenced `intelligence-ui`
/// body, handling leading prose or unescaped inner quotes around HTML.
Map<String, Object?>? tryRecoverIuiSpec(String raw) {
  final trimmedRaw = raw.trim();
  if (trimmedRaw.isEmpty) return null;
  try {
    final decoded = jsonDecode(trimmedRaw);
    if (decoded is Map) return Map<String, Object?>.from(decoded);
  } catch (e, st) {
          mozeLog.warn('iui_spec', 'caught exception in iui_spec.from', e, st);
        }
  final firstBrace = trimmedRaw.indexOf('{');
  final lastBrace = trimmedRaw.lastIndexOf('}');
  if (firstBrace >= 0 && lastBrace > firstBrace) {
    final sliced = trimmedRaw.substring(firstBrace, lastBrace + 1);
    try {
      final decoded = jsonDecode(sliced);
      if (decoded is Map) return Map<String, Object?>.from(decoded);
    } catch (e, st) {
          mozeLog.warn('iui_spec', 'caught exception in iui_spec.from', e, st);
        }
    final htmlField = RegExp(r'"html"\s*:\s*"([\s\S]*)"\s*(?:,[\s\S]*)?\}$')
        .firstMatch(sliced);
    if (htmlField != null) {
      final recoveredHtml = htmlField
          .group(1)!
          .replaceAll(r'\"', '"')
          .replaceAll(r'\n', '\n')
          .replaceAll(r'\t', '\t')
          .replaceAll(r'\\', '\\')
          .trim();
      if (recoveredHtml.isNotEmpty) {
        final titleMatch =
            RegExp(r'"title"\s*:\s*"([^"]*)"').firstMatch(sliced);
        final summaryMatch = RegExp(r'"(?:summary|caption)"\s*:\s*"([^"]*)"')
            .firstMatch(sliced);
        return <String, Object?>{
          'kind': 'html',
          'title': titleMatch?.group(1) ??
              extractIuiHtmlTitle(recoveredHtml) ??
              'Interactive HTML',
          if (summaryMatch != null) 'summary': summaryMatch.group(1),
          'html': recoveredHtml,
        };
      }
    }
  }
  final literalHtml = _rawHtmlDoc.firstMatch(trimmedRaw);
  if (literalHtml != null) {
    final html = (literalHtml.group(1) ?? literalHtml.group(2) ?? '').trim();
    if (html.isNotEmpty) {
      return <String, Object?>{
        'kind': 'html',
        'title': extractIuiHtmlTitle(html) ?? 'Interactive HTML',
        'html': html,
      };
    }
  }
  return null;
}

/// Only complete object boundaries are visible during streaming. Never try to
/// repair an arbitrary JSON prefix or run a partial action.
Map<String, Object?>? streamingFlow(String input) {
  if (input.length > 65536 ||
      !RegExp(r'^\s*\{\s*"kind"\s*:\s*"answer"\s*,').hasMatch(input)) {
    return null;
  }
  var depth = 0, end = 0;
  bool quoted = false, escaped = false;
  for (var i = 0; i < input.length; i++) {
    final c = input.codeUnitAt(i);
    if (escaped) {
      escaped = false;
      continue;
    }
    if (quoted && c == 92) {
      escaped = true;
      continue;
    }
    if (c == 34) quoted = !quoted;
    if (quoted) continue;
    if (c == 123 || c == 91) depth++;
    if (c == 125 || c == 93) depth--;
    if (depth < 0 || depth > 16) return null;
    if (depth == 2 && c == 125) end = i + 1;
  }
  if (end == 0) return null;
  try {
    final obj = jsonDecode('${input.substring(0, end)}]}');
    if (obj is Map<String, Object?> &&
        obj['blocks'] is List &&
        !obj.containsKey('widgetId')) {
      return obj;
    }
  } on FormatException {
    return null;
  }
  return null;
}

/// Parses a message into ordered markdown prose, normalized IUI cards,
/// streaming placeholders, and broken-card fallbacks.
///
/// Respects CommonMark fence nesting: an `intelligence-ui` block inside a
/// longer outer fence (such as ````text`) remains literal code prose.
List<IuiMessageSegment> parseIuiMessageBlocks(
  String text, {
  bool isStreaming = false,
  String defaultHtmlTitle = 'Interactive page',
}) {
  if (text.isEmpty) return const [];
  final segments = <IuiMessageSegment>[];
  var cursor = 0;
  var slot = 0;

  void emitProse(String chunk) {
    if (chunk.trim().isEmpty) return;
    // Also detect standalone raw HTML documents outside fenced blocks.
    var htmlStart = 0;
    for (final m in _rawHtmlDoc.allMatches(chunk)) {
      final before = chunk.substring(htmlStart, m.start).trim();
      if (before.isNotEmpty) segments.add(IuiMarkdownSegment(before));
      final html = (m.group(1) ?? m.group(2) ?? '').trim();
      if (html.isNotEmpty) {
        segments.add(IuiSpecSegment(
          slot: slot++,
          raw: html,
          isHtmlFence: true,
          spec: normalizeIuiSpec({
            'kind': 'html',
            'title': extractIuiHtmlTitle(html) ?? defaultHtmlTitle,
            'html': html,
          }),
        ));
      }
      htmlStart = m.end;
    }
    final tail = chunk.substring(htmlStart).trim();
    if (tail.isNotEmpty) segments.add(IuiMarkdownSegment(tail));
  }

  String? outerFence;
  String? activeFenceChar;
  var activeFenceLen = 0;
  String? activeLang; // 'iui' or 'html'
  int? payloadStart;

  for (final match in _fenceDelimiter.allMatches(text)) {
    final run = match.group(1)!;
    final info = match.group(2)!.trim();
    final runChar = run[0];

    if (outerFence == null && activeLang == null) {
      final iuiMatch = _iuiFenceLang.firstMatch(info);
      final htmlMatch = iuiMatch == null ? _htmlFenceLang.firstMatch(info) : null;
      if (iuiMatch == null && htmlMatch == null) {
        // Non-IUI fence: track so nested ```intelligence-ui inside it stays literal code.
        outerFence = run;
        activeFenceChar = runChar;
        activeFenceLen = run.length;
        continue;
      }

      final prose = text.substring(cursor, match.start);
      emitProse(prose);

      final langMatch = iuiMatch ?? htmlMatch!;
      final rest = info.substring(langMatch.end).trim();
      // Support single-line fenced payloads like: ```intelligence-ui {"kind":...} ```
      if (iuiMatch != null &&
          rest.startsWith('{') &&
          rest.endsWith(run) &&
          rest.length > run.length) {
        final inlineBody = rest.substring(0, rest.length - run.length).trim();
        final recovered = tryRecoverIuiSpec(inlineBody);
        if (recovered != null) {
          segments.add(IuiSpecSegment(
            slot: slot++,
            raw: inlineBody,
            spec: normalizeIuiSpec(recovered),
          ));
        } else {
          segments.add(IuiBrokenSegment(inlineBody));
        }
        cursor = match.end;
        continue;
      }

      activeLang = iuiMatch != null ? 'iui' : 'html';
      activeFenceChar = runChar;
      activeFenceLen = run.length;
      payloadStart = iuiMatch != null && rest.startsWith('{')
          ? match.start + match.group(0)!.indexOf('{')
          : match.end;
      continue;
    }

    // Check closing fence: same char, at least as long, empty info string.
    final isClose = runChar == activeFenceChar &&
        run.length >= activeFenceLen &&
        info.isEmpty;
    if (!isClose) continue;

    if (outerFence != null) {
      outerFence = null;
      activeFenceChar = null;
      activeFenceLen = 0;
      continue;
    }

    if (activeLang != null && payloadStart != null) {
      final body = text.substring(payloadStart, match.start).trim();
      if (activeLang == 'html') {
        if (body.isNotEmpty) {
          segments.add(IuiSpecSegment(
            slot: slot++,
            raw: body,
            isHtmlFence: true,
            spec: normalizeIuiSpec({
              'kind': 'html',
              'title': extractIuiHtmlTitle(body) ?? defaultHtmlTitle,
              'html': body,
            }),
          ));
        }
      } else {
        final recovered = tryRecoverIuiSpec(body);
        if (recovered != null) {
          segments.add(IuiSpecSegment(
            slot: slot++,
            raw: body,
            spec: normalizeIuiSpec(recovered),
          ));
        } else {
          segments.add(IuiBrokenSegment(body));
        }
      }
      cursor = match.end;
      activeLang = null;
      activeFenceChar = null;
      activeFenceLen = 0;
      payloadStart = null;
    }
  }

  if (activeLang != null && payloadStart != null) {
    final trailingBody = text.substring(payloadStart).trim();
    if (isStreaming) {
      final partial = activeLang == 'html' ? null : streamingFlow(trailingBody);
      if (partial != null) {
        segments.add(IuiSpecSegment(slot: slot, raw: trailingBody, spec: normalizeIuiSpec(partial)));
      }
      segments.add(const IuiStreamingSegment());
    } else if (activeLang == 'html') {
      if (trailingBody.isNotEmpty) {
        final htmlClosed = _rawHtmlDoc.firstMatch(trailingBody);
        if (htmlClosed != null) {
          final html =
              (htmlClosed.group(1) ?? htmlClosed.group(2) ?? '').trim();
          segments.add(IuiSpecSegment(
            slot: slot++,
            raw: trailingBody,
            isHtmlFence: true,
            spec: normalizeIuiSpec({
              'kind': 'html',
              'title': extractIuiHtmlTitle(html) ?? defaultHtmlTitle,
              'html': html,
            }),
          ));
        } else {
          segments.add(IuiBrokenSegment(trailingBody));
        }
      }
    } else {
      final recovered = tryRecoverIuiSpec(trailingBody);
      if (recovered != null) {
        segments.add(IuiSpecSegment(
          slot: slot++,
          raw: trailingBody,
          spec: normalizeIuiSpec(recovered),
        ));
      } else if (trailingBody.isNotEmpty) {
        segments.add(IuiBrokenSegment(trailingBody));
      }
    }
  } else {
    emitProse(text.substring(cursor));
  }

  if (segments.isEmpty && text.trim().isNotEmpty) {
    return [IuiMarkdownSegment(text)];
  }
  return segments;
}

/// Computes an isolated, WidgetStore-safe key (`[A-Za-z0-9_-]`, <= 80 chars).
String iuiScopeStateKey({
  required String kind,
  required String messageId,
  int cardIndex = 0,
  String? stateScope,
}) {
  final prefix = switch (kind.toLowerCase()) {
    'quiz' || 'flashcards' => 'quiz',
    'study-steps' => 'study',
    'follow-up' => 'follow',
    'answer' => 'answer',
    _ => 'tasks',
  };
  final safeMsg = messageId.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '');
  final scope = stateScope?.trim() ?? '';
  if (scope.isEmpty && cardIndex == 0 && safeMsg.isNotEmpty && prefix.length + 1 + safeMsg.length <= 80) {
    return '$prefix-$safeMsg';
  }
  final scopeHash = scope.isEmpty ? 'local' : _fnv1a36(scope);
  final msgHash = _fnv1a36(messageId);
  final slug = safeMsg.isEmpty ? 'msg' : (safeMsg.length > 20 ? safeMsg.substring(0, 20) : safeMsg);
  final key = '$prefix-c$cardIndex-$scopeHash-$msgHash-$slug';
  return key.length <= 80 ? key : key.substring(0, 80);
}

/// Legacy single-card state key (`quiz-<id>` / `tasks-<id>`) used prior to
/// multi-card & workspace/session isolation.
String? iuiLegacyStateKey(String kind, String messageId) {
  final safeMsg = messageId.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '');
  if (safeMsg.isEmpty) return null;
  final prefix = switch (kind.toLowerCase()) {
    'quiz' || 'flashcards' => 'quiz',
    'tasks' => 'tasks',
    'study-steps' => 'study',
    _ => null,
  };
  if (prefix == null) return null;
  final raw = '$prefix-$safeMsg';
  return raw.length <= 80 ? raw : raw.substring(0, 80);
}

String _fnv1a36(String input) {
  var hash = 0x811c9dc5;
  final units = utf8.encode(input);
  for (final byte in units) {
    hash ^= byte;
    hash = (hash * 0x01000193) & 0xFFFFFFFF;
  }
  var hash2 = 0x9e3779b9;
  for (var i = units.length - 1; i >= 0; i--) {
    hash2 ^= units[i];
    hash2 = (hash2 * 0x85ebca6b) & 0xFFFFFFFF;
  }
  return '${hash.toRadixString(36)}${hash2.toRadixString(36)}';
}

const Set<String> _widgetTreeTypes = {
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

const Map<String, String> _kindAliases = {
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
  // New assistant kinds & aliases
  'agenda': 'agenda',
  'schedule': 'agenda',
  'day-plan': 'agenda',
  'day_plan': 'agenda',
  'calendar-preview': 'agenda',
  'agenda-plan': 'agenda',
  'itinerary': 'itinerary',
  'trip': 'itinerary',
  'route': 'itinerary',
  'transit': 'itinerary',
  'journey': 'itinerary',
  'travel-plan': 'itinerary',
  'decision': 'decision',
  'options': 'decision',
  'pros-cons': 'decision',
  'tradeoff': 'decision',
  'choice': 'decision',
  'compare-options': 'decision',
  'budget': 'budget',
  'expense': 'budget',
  'expenses': 'budget',
  'spending': 'budget',
  'allowance': 'budget',
  'budget-plan': 'budget',
  'study-steps': 'study-steps',
  'study_steps': 'study-steps',
  'step-by-step': 'study-steps',
  'solution': 'study-steps',
  'walkthrough': 'study-steps',
  'tutor-steps': 'study-steps',
  'derivation': 'study-steps',
  'file-diff': 'file-diff',
  'file_diff': 'file-diff',
  'diff': 'file-diff',
  'patch': 'file-diff',
  'changes': 'file-diff',
  'code-diff': 'file-diff',
  'follow-up': 'follow-up',
  'follow_up': 'follow-up',
  'followup': 'follow-up',
  'followups': 'follow-up',
  'follow-ups': 'follow-up',
  'inbox-triage': 'follow-up',
  'waiting-reply': 'follow-up',
  'replies': 'follow-up',
  'sources': 'sources',
  'citations': 'sources',
  'citation': 'sources',
  'references': 'sources',
  'refs': 'sources',
  'bibliography': 'sources',
  'evidence': 'sources',
  // Standalone teaching visuals
  'visual': 'visual',
  'figure': 'visual',
  'geometry': 'visual',
  'plane-geometry': 'visual',
  'triangle': 'visual',
  'vector': 'visual',
  'vectors': 'visual',
  'force': 'visual',
  'forces': 'visual',
  'physics': 'visual',
  'number-line': 'visual',
  'numberline': 'visual',
  'number_line': 'visual',
  'interval': 'visual',
  'intervals': 'visual',
  'inequality': 'visual',
  'integral': 'visual',
  'calculus': 'visual',
  // IUI 2.0 kinds & aliases
  'glossary': 'glossary',
  'terms': 'glossary',
  'callout': 'callout',
  'annotate': 'callout',
  'toc': 'toc',
  'outline': 'toc',
  'bilingual': 'bilingual',
  'translation': 'bilingual',
  'editable-snippet': 'editable-snippet',
  'ask-followup': 'ask-followup',
  'inline-var': 'inline-var',
  'radar': 'radar',
  'radar-chart': 'radar',
  'heatmap': 'heatmap',
  'heat-map': 'heatmap',
  'box-plot': 'box-plot',
  'boxplot': 'box-plot',
  'waterfall': 'waterfall',
  'treemap': 'treemap',
  'sankey': 'sankey',
  'gantt': 'gantt',
  'calendar-heatmap': 'calendar-heatmap',
  'parametric': 'parametric',
  'polar': 'parametric',
  'surface-3d': 'surface-3d',
  'plot-3d': 'surface-3d',
  '3d-surface': 'surface-3d',
  'schematic': 'schematic',
  'circuit': 'schematic',
  'optics': 'schematic',
  'mechanics': 'schematic',
  'canvas': 'canvas',
  'animator': 'animator',
  'playback': 'animator',
  'week-plan': 'week-plan',
  'habit-tracker': 'habit-tracker',
  'habits': 'habit-tracker',
  'weather-compare': 'weather-compare',
  'booking': 'booking',
  'flights': 'booking',
  'recipe': 'recipe',
  'goal-review': 'goal-review',
  'email-draft': 'email-draft',
  'file-preview': 'file-preview',
  'doc-review': 'doc-review',
  'sheet': 'spreadsheet',
  'meeting-notes': 'meeting-notes',
  'source-matrix': 'source-matrix',
  'report': 'report',
  'batch-preview': 'batch-preview',
  'mind-map': 'mind-map',
  'mindmap': 'mind-map',
  'language-study': 'language-study',
  'history-timeline': 'history-timeline',
  'code-tabs': 'code-tabs',
  'file-tree': 'file-tree',
  'task-log': 'task-log',
  'error-card': 'error-card',
  'device-status': 'device-status',
  'handoff': 'handoff',
  'permission-confirm': 'permission-confirm',
  'unit-converter': 'unit-converter',
  'convert': 'unit-converter',
  'date-calc': 'date-calc',
  'timezone': 'timezone',
  'world-clock': 'timezone',
  'dynamic-form': 'dynamic-form',
  'wizard': 'wizard',
  'timer': 'timer',
  'pomodoro': 'timer',
  'countdown': 'timer',
};

const Set<String> _variantKinds = {
  'agenda',
  'itinerary',
  'decision',
  'budget',
  'study-steps',
  'file-diff',
  'follow-up',
  'sources',
  'visual',
};

/// Tolerant normalizer for bot-authored Intelligence-UI specs.
Map<String, Object?> normalizeIuiSpec(Map<String, Object?> raw) {
  var spec = Map<String, Object?>.from(raw);
  if (spec['root'] is Map &&
      spec['kind'] == null &&
      !_widgetTreeTypes.contains('${spec['type'] ?? ''}')) {
    final inner = Map<String, Object?>.from(spec['root'] as Map);
    spec.remove('root');
    spec = {...spec, ...inner};
  }
  if (spec['spec'] is Map) {
    final inner = Map<String, Object?>.from(spec['spec'] as Map);
    spec.remove('spec');
    final outerKind = '${spec['kind'] ?? ''}'.trim().toLowerCase();
    final outerType = '${spec['type'] ?? ''}'.trim().toLowerCase();
    final innerKind = '${inner['kind'] ?? ''}'.trim();
    spec = {
      ...spec,
      ...inner,
      if (innerKind.isEmpty &&
          outerKind.isNotEmpty &&
          outerKind != 'interactive' &&
          outerKind != 'intelligence-ui')
        'kind': spec['kind'],
      if (inner['title'] == null && spec['title'] != null) 'title': spec['title'],
      if (inner['caption'] == null && spec['caption'] != null)
        'caption': spec['caption'],
      if (inner['subtitle'] == null && spec['subtitle'] != null)
        'subtitle': spec['subtitle'],
      if (inner['variant'] == null && spec['variant'] != null)
        'variant': spec['variant'],
    };
    if (outerType == 'intelligence-ui' && inner['type'] == null) {
      spec['type'] = 'intelligence-ui';
    }
  }

  final type = '${spec['type'] ?? ''}'.trim();
  if (_widgetTreeTypes.contains(type) && spec['kind'] == null) return spec;

  var rawKind = '${spec['kind'] ?? type}'.trim().toLowerCase();
  var kind = _kindAliases[rawKind] ?? rawKind;
  final variantRaw = '${spec['variant'] ?? ''}'.trim().toLowerCase();
  final variantMapped = _kindAliases[variantRaw] ?? variantRaw;
  if (_variantKinds.contains(variantMapped) &&
      (kind.isEmpty ||
          const {
            'cards',
            'comparison',
            'progress',
            'tasks',
            'finance',
            'dashboard',
            'usage',
            'status',
            'kv',
            'code',
            'accordion',
            'interactive',
          }.contains(kind))) {
    kind = variantMapped;
  }

  spec['kind'] = kind;
  spec['title'] ??= spec['heading'] ?? spec['name'];
  spec['caption'] ??=
      spec['subtitle'] ?? spec['description'] ?? spec['summary'];
  spec['fallback_text'] ??=
      spec['fallbackText'] ?? spec['text'] ?? spec['body'];

  switch (kind) {
    case 'actions':
      final actions = iuiMapList(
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
      final fields = iuiMapList(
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
      final questions = iuiMapList(
          spec['questions'] ?? spec['cards'] ?? spec['items'] ?? spec['quiz'],
          stringKey: 'q');
      spec['questions'] = [
        for (var i = 0; i < questions.length; i++)
          () {
            final rawOpts = questions[i]['options'] is List
                ? (questions[i]['options'] as List)
                : (questions[i]['choices'] is List
                    ? (questions[i]['choices'] as List)
                    : const []);
            final normalizedOpts = <Map<String, Object?>>[];
            int? detectedCorrect;
            for (var j = 0; j < rawOpts.length; j++) {
              final source = rawOpts[j];
              if (source is Map) {
                final isCorrect = source['correct'] == true;
                if (isCorrect && detectedCorrect == null) detectedCorrect = j;
                normalizedOpts.add({
                  'text':
                      '${source['text'] ?? source['label'] ?? source['value'] ?? ''}',
                  'label':
                      '${source['label'] ?? source['text'] ?? source['value'] ?? ''}',
                  if (source.containsKey('correct')) 'correct': isCorrect,
                });
              } else {
                normalizedOpts.add({'text': '$source', 'label': '$source'});
              }
            }
            var correctIdx = questions[i]['correctIndex'] ??
                questions[i]['answerIndex'] ??
                detectedCorrect;
            if (correctIdx == null && questions[i]['correct'] is int) {
              correctIdx = questions[i]['correct'];
            } else if (correctIdx == null && questions[i]['answer'] is int) {
              correctIdx = questions[i]['answer'];
            } else if (correctIdx == null && questions[i]['answer'] is String) {
              final ans = '${questions[i]['answer']}'.trim();
              final matched = normalizedOpts
                  .indexWhere((o) => '${o['text']}'.trim() == ans);
              if (matched >= 0) correctIdx = matched;
            }
            return {
              ...questions[i],
              'q':
                  '${questions[i]['q'] ?? questions[i]['question'] ?? questions[i]['prompt'] ?? questions[i]['front'] ?? questions[i]['title'] ?? 'Question ${i + 1}'}',
              'a':
                  '${questions[i]['a'] ?? questions[i]['answer'] ?? questions[i]['back'] ?? ''}',
              'options': normalizedOpts,
              if (correctIdx != null) 'correctIndex': correctIdx,
              'hint': '${questions[i]['hint'] ?? ''}',
              'explanation':
                  '${questions[i]['explanation'] ?? questions[i]['why'] ?? questions[i]['a'] ?? questions[i]['answer'] ?? ''}',
            };
          }()
      ];
      break;
    case 'calculator':
      final sliders = iuiMapList(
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
      spec['readouts'] = iuiMapList(
          spec['readouts'] ??
              spec['outputs'] ??
              spec['results'] ??
              spec['metrics'],
          stringKey: 'label');
      spec['breakdown'] = iuiMapList(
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
      spec['steps'] = iuiMapList(spec['steps'], stringKey: 'text');
      break;
    case 'cards':
    case 'comparison':
      final cards = iuiMapList(
          spec['cards'] ?? spec['items'] ?? spec['entries'] ?? spec['options'],
          stringKey: 'title');
      spec['cards'] = [
        for (final card in cards)
          {
            ...card,
            'title': '${card['title'] ?? card['label'] ?? card['name'] ?? ''}',
            'subtitle': card['subtitle'] ??
                card['description'] ??
                card['text'] ??
                '',
            'fields': iuiFields(card),
          }
      ];
      break;
    case 'dashboard':
      final metrics = iuiMapList(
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
          spec['datasets'] == null &&
          spec['values'] == null &&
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
      final tasks = iuiMapList(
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
      final sections = iuiMapList(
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
      final nodes = iuiMapList(spec['nodes'] ?? spec['steps'] ?? spec['items'],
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
      final items = iuiMapList(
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
      final markers = iuiMapList(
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
      final rows = iuiMapList(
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
      final rows = iuiMapList(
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
      final steps = iuiMapList(
          spec['steps'] ?? spec['items'] ?? spec['stages'],
          stringKey: 'label');
      spec['steps'] = [
        for (final step in steps)
          {
            ...step,
            'label': '${step['label'] ?? step['title'] ?? step['name'] ?? ''}',
            'state':
                '${step['state'] ?? step['status'] ?? (step['done'] == true ? 'done' : 'pending')}'
                    .toLowerCase(),
            'detail': '${step['detail'] ?? step['subtitle'] ?? ''}',
          }
      ];
      break;
    case 'metric':
      if (spec['value'] == null &&
          (spec['metrics'] != null || spec['items'] != null)) {
        spec['kind'] = 'dashboard';
        spec['metrics'] = iuiMapList(spec['metrics'] ?? spec['items'],
            stringKey: 'label');
      }
      break;
    case 'usage':
      spec['service'] ??= spec['title'] ?? '';
      spec['meters'] = iuiMapList(
          spec['meters'] ?? spec['items'] ?? spec['quotas'],
          stringKey: 'label');
      break;
    case 'link':
      spec['url'] ??= spec['href'] ?? spec['target'] ?? '';
      spec['label'] ??= spec['title'] ?? spec['url'] ?? '';
      break;
    case 'flashcards':
      final cards = iuiMapList(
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
    // Domain facts
    case 'weather':
      spec['hours'] = iuiMapList(spec['hours'] ?? spec['hourly'], stringKey: 'time');
      spec['days'] = iuiMapList(spec['days'] ?? spec['daily'] ?? spec['forecast'],
          stringKey: 'day');
      break;
    case 'finance':
      spec['items'] = iuiMapList(
          spec['items'] ?? spec['holdings'] ?? spec['entries'] ?? spec['accounts'],
          stringKey: 'label');
      break;
    case 'sports':
      spec['matches'] = iuiMapList(
          spec['matches'] ?? spec['games'] ?? spec['items'] ?? spec['events'],
          stringKey: 'home');
      break;
    case 'shopping':
      spec['products'] = iuiMapList(
          spec['products'] ?? spec['items'] ?? spec['cards'],
          stringKey: 'name');
      break;
    case 'restaurant':
      spec['restaurants'] = iuiMapList(
          spec['restaurants'] ?? spec['places'] ?? spec['items'] ?? spec['cards'],
          stringKey: 'name');
      break;
    // New assistant kinds
    case 'agenda':
      spec['items'] = iuiMapList(
          spec['items'] ?? spec['events'] ?? spec['entries'] ?? spec['cards'] ?? spec['steps'],
          stringKey: 'title');
      break;
    case 'itinerary':
      spec['legs'] = iuiMapList(
          spec['legs'] ?? spec['segments'] ?? spec['steps'] ?? spec['items'] ?? spec['cards'],
          stringKey: 'title');
      break;
    case 'decision':
      final opts = iuiMapList(
          spec['options'] ?? spec['cards'] ?? spec['items'] ?? spec['candidates'],
          stringKey: 'title');
      spec['options'] = [
        for (final opt in opts)
          {
            ...opt,
            'title': '${opt['title'] ?? opt['name'] ?? opt['label'] ?? ''}',
            'summary': '${opt['summary'] ?? opt['subtitle'] ?? opt['description'] ?? ''}',
            'fields': iuiFields(opt),
          }
      ];
      break;
    case 'budget':
      spec['categories'] = iuiMapList(
          spec['categories'] ?? spec['items'] ?? spec['entries'] ?? spec['breakdown'],
          stringKey: 'label');
      break;
    case 'study-steps':
      spec['steps'] = iuiMapList(
          spec['steps'] ?? spec['sections'] ?? spec['items'] ?? spec['cards'],
          stringKey: 'title');
      break;
    case 'visual':
      if (spec['visualType'] == null &&
          rawKind.isNotEmpty &&
          rawKind != 'visual' &&
          rawKind != 'figure' &&
          rawKind != 'intelligence-ui') {
        spec['visualType'] = rawKind;
      } else if (spec['visualType'] == null &&
          variantRaw.isNotEmpty &&
          variantRaw != 'visual' &&
          variantRaw != 'figure') {
        spec['visualType'] = variantRaw;
      }
      break;
    case 'file-diff':
      spec['files'] = iuiMapList(spec['files'], stringKey: 'path');
      spec['hunks'] = iuiMapList(spec['hunks'], stringKey: 'header');
      break;
    case 'follow-up':
      spec['items'] = iuiMapList(
          spec['items'] ?? spec['threads'] ?? spec['messages'] ?? spec['tasks'] ?? spec['cards'],
          stringKey: 'title');
      break;
    case 'sources':
      spec['items'] = iuiMapList(
          spec['items'] ?? spec['sources'] ?? spec['citations'] ?? spec['refs'] ?? spec['cards'],
          stringKey: 'title');
      break;
  }
  spec['fallback_text'] ??=
      spec['fallbackText'] ?? spec['text'] ?? spec['body'];
  return spec;
}

List<Map<String, Object?>> iuiMapList(Object? value,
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

List<Map<String, Object?>> iuiFields(Map<String, Object?> card) {
  final source = card['fields'] ??
      card['metrics'] ??
      card['facts'] ??
      card['attributes'] ??
      card['data'];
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

double? iuiAsFiniteDouble(Object? raw) {
  if (raw is num) {
    final d = raw.toDouble();
    return d.isFinite ? d : null;
  }
  if (raw is String) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final parsed = double.tryParse(trimmed);
    return (parsed != null && parsed.isFinite) ? parsed : null;
  }
  return null;
}

String iuiFormatNumber(double v, {int maxDecimals = 2}) {
  if (!v.isFinite) return '—';
  if ((v - v.roundToDouble()).abs() < 1e-6) return '${v.round()}';
  final s = v.toStringAsFixed(maxDecimals);
  return s.contains('.') ? s.replaceFirst(RegExp(r'\.?0+$'), '') : s;
}

String iuiString(Object? raw) {
  if (raw == null) return '';
  if (raw is num) return raw.isFinite ? iuiFormatNumber(raw.toDouble()) : '';
  return '$raw'.trim();
}

String iuiDisplayValue(Object? raw, {String emptyFallback = '—'}) {
  if (raw == null) return emptyFallback;
  if (raw is bool) return raw ? '✓' : '—';
  if (raw is num) {
    final d = raw.toDouble();
    return d.isFinite ? iuiFormatNumber(d) : emptyFallback;
  }
  final s = '$raw'.trim();
  return s.isEmpty ? emptyFallback : s;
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
    } else if (data.values.every((value) => value is num || value == null)) {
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

  final chartTypeDefault =
      '${spec['chartType'] ?? spec['variant'] ?? (spec['type'] != 'intelligence-ui' && spec['type'] != 'Chart' ? spec['type'] : null) ?? 'bar'}'
          .trim()
          .toLowerCase();

  var labelList = labels.map((e) => '$e').toList();
  var invalidCount = 0;
  final normalized = <Map<String, Object?>>[];
  if (series is List) {
    for (var i = 0; i < series.length; i++) {
      final item = series[i];
      final map =
          item is Map ? Map<String, Object?>.from(item) : <String, Object?>{};
      final seriesType =
          '${map['type'] ?? chartTypeDefault}'.trim().toLowerCase();
      var values =
          map['data'] ?? map['values'] ?? map['points'] ?? map['y'] ?? const [];
      if (values is Map) {
        if (labelList.isEmpty) {
          labelList = values.keys.map((key) => '$key').toList();
        }
        values = values.values.toList();
      }
      final outValues = <Object?>[];
      if (values is List) {
        for (var idx = 0; idx < values.length; idx++) {
          final point = values[idx];
          if (point == null) {
            outValues.add(null);
            continue;
          }
          if (point is List) {
            if (point.length >= 2) {
              final x = iuiAsFiniteDouble(point[0]);
              final y = iuiAsFiniteDouble(point[1]);
              if (x != null && y != null) {
                outValues.add(<double>[x, y]);
              } else {
                invalidCount++;
                outValues.add(null);
              }
            } else if (point.isNotEmpty) {
              final v = iuiAsFiniteDouble(point[0]);
              if (v == null) invalidCount++;
              outValues.add(v);
            } else {
              invalidCount++;
              outValues.add(null);
            }
            continue;
          }
          if (point is Map) {
            final y = iuiAsFiniteDouble(
                point['y'] ?? point['value'] ?? point['v']);
            final x = iuiAsFiniteDouble(point['x']);
            if (y == null) {
              invalidCount++;
              outValues.add(null);
            } else if (x != null) {
              outValues.add(<double>[x, y]);
            } else {
              outValues.add(y);
            }
            final ptLabel =
                point['label'] ?? point['name'] ?? point['category'];
            if (ptLabel != null && labelList.length <= idx) {
              while (labelList.length < idx) {
                labelList.add('#${labelList.length + 1}');
              }
              labelList.add('$ptLabel');
            }
            continue;
          }
          final v = iuiAsFiniteDouble(point);
          if (v == null) invalidCount++;
          outValues.add(v);
        }
      } else if (values != const []) {
        invalidCount++;
      }
      normalized.add({
        'name':
            '${map['name'] ?? map['label'] ?? map['title'] ?? 'Series ${i + 1}'}',
        'type': seriesType.isEmpty ? 'bar' : seriesType,
        'data': outValues,
        if (map['target'] != null) 'target': map['target'],
      });
    }
  }
  return {
    'series': normalized,
    'labels': labelList,
    'type': chartTypeDefault.isEmpty ? 'bar' : chartTypeDefault,
    if (invalidCount > 0) '_invalidPointCount': invalidCount,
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
