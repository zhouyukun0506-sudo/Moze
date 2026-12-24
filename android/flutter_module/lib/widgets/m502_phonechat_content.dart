import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../core/moze_bridge.dart';
import '../features/iui/iui_card.dart';
import 'chat_markdown.dart';
import 'moze_product_components.dart';

/// The phone projects message text, never Mac widget IDs, callback handles
/// or permissions to load a local file/URL. Keep rich rendering on that side
/// of the boundary. State lives only for this message in this grant.
class MozePairedMessageContent extends StatefulWidget {
  const MozePairedMessageContent({
    required this.messageId,
    required this.text,
    required this.own,
    this.onUseDraft,
    super.key,
  });

  final String messageId;
  final String text;
  final bool own;

  /// Omit when displaying a read-only comparison. No actions enter that pane.
  final bool Function(String)? onUseDraft;

  @override
  State<MozePairedMessageContent> createState() => _PhoneContentState();
}

class _PhoneContentState extends State<MozePairedMessageContent> {
  late List<Widget> _blocks;
  String? _offer;
  final _cards = <int, (String, Key)>{};

  @override
  void initState() {
    super.initState();
    _blocks = _parse();
  }

  @override
  void didUpdateWidget(MozePairedMessageContent oldWidget) {
    super.didUpdateWidget(oldWidget);
    final changed = oldWidget.messageId != widget.messageId ||
        oldWidget.own != widget.own ||
        (oldWidget.onUseDraft == null) != (widget.onUseDraft == null);
    if (changed) _cards.clear();
    if (changed || oldWidget.text != widget.text) {
      _offer = null;
      _blocks = _parse();
    }
  }

  // Parse line fences rather than splitting on any triple backtick. A code
  // sample inside a longer fence remains a code sample, even if it contains
  // a syntactically valid card. An unfinished block must never flash JSON.
  static final _delimiter =
      RegExp(r'^ {0,3}(`{3,}|~{3,})([^\r\n]*)\r?$', multiLine: true);
  static final _language = RegExp(r'^intelligence-ui\b', caseSensitive: false);

  List<Widget> _parse() {
    final source = widget.text;
    final parts = <Widget>[];
    final tables = _PeerTableBudget();
    int cursor = 0;
    int ordinal = 0;
    String? marker;
    int? payloadStart;
    void prose(int end) {
      final section = cursor == 0 && end == source.length
          ? source
          : source.substring(cursor, end).trim();
      if (section.isNotEmpty) {
        parts.add(ChatMarkdown(
            data: section,
            compact: widget.own,
            selectable: false,
            allowExternalResources: false));
      }
    }

    void card(String payload) {
      final raw = payload.trim();
      final slot = ordinal++;
      final spec = _validatedSpec(raw, tables);
      if (spec == null) {
        _cards.remove(slot);
        parts.add(IuiBrokenCard(key: UniqueKey(), raw: raw));
        return;
      }
      final old = _cards[slot];
      final key = old != null && old.$1 == raw ? old.$2 : UniqueKey();
      _cards[slot] = (raw, key);
      final preview = widget.onUseDraft == null;
      final native = FlutterIuiCard(
        key: key,
        pairedPhone: true,
        previewOnly: preview,
        messageId: widget.messageId,
        cardIndex: slot,
        persistState: false,
        rev: 0,
        root: spec,
        onPress: (_, __) async {
          if (mounted && !preview) {
            showMozeNotice(
                context,
                mozeT(
                    context, 'Use this action on your phone.', '请在手机上执行这项操作。'));
          }
        },
        // Never send a bot-provided action or autofill an autosaving draft
        // on a single click. Surface the exact text until explicitly accepted.
        onPrompt: (prompt) {
          if (mounted && !preview && prompt.trim().isNotEmpty) {
            setState(() => _offer = prompt);
          }
        },
      );
      parts.add(
          preview ? ExcludeFocus(child: IgnorePointer(child: native)) : native);
    }

    if (source.toLowerCase().contains('intelligence-ui')) {
      for (final match in _delimiter.allMatches(source)) {
        final run = match[1]!;
        final info = match[2]!.trim();
        if (marker == null) {
          marker = run;
          final lang = _language.firstMatch(info);
          if (lang == null) continue;
          prose(match.start);
          final rest = info.substring(lang.end).trim();
          if (rest.startsWith('{') && rest.endsWith(run)) {
            card(rest.substring(0, rest.length - run.length));
            cursor = match.end;
            marker = null;
          } else {
            payloadStart = rest.startsWith('{')
                ? match.start + match[0]!.indexOf('{')
                : match.end;
          }
        } else if (run.startsWith(marker) && info.isEmpty) {
          if (payloadStart != null) {
            card(source.substring(payloadStart, match.start));
            cursor = match.end;
          }
          marker = null;
          payloadStart = null;
        }
      }
    }
    if (payloadStart != null) {
      parts.add(const IuiStreamingPlaceholder());
    } else {
      prose(source.length);
    }
    _cards.removeWhere((i, _) => i >= ordinal);
    return parts;
  }

  @override
  Widget build(BuildContext context) {
    final proposal = _offer;
    // Keep the same parent for a single card when a prompt review or a
    // trailing streamed paragraph appears. Otherwise a form loses its fields.
    if (_blocks.length == 1 && _blocks.first is ChatMarkdown) {
      return _blocks.first;
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      spacing: 9,
      children: [
        ..._blocks,
        if (proposal != null)
          Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(mozeT(context, 'Add to the phone draft?', '添加到手机草稿？'),
                style: Theme.of(context).textTheme.titleSmall),
            Text(proposal),
            Wrap(children: [
              TextButton(
                  onPressed: () => setState(() => _offer = null),
                  child: Text(mozeT(context, 'Cancel', '取消'))),
              FilledButton.tonal(
                  onPressed: () {
                    if (widget.onUseDraft?.call(proposal) == true && mounted) {
                      setState(() => _offer = null);
                    }
                  },
                  child: Text(mozeT(context, 'Add to draft', '添加到草稿'))),
            ]),
          ]),
      ],
    );
  }
}

/// Count the cells Flutter will actually lay out, including the header.
/// Empty objects and short lists still materialize a complete DataRow. Share
/// the allowance across fences so splitting a grid cannot multiply the work.
class _PeerTableBudget {
  int _cells = 512;
  int _characters = 32768;

  int _checkShape(Map spec) {
    final columns = spec['columns'] ?? spec['headers'] ?? spec['fields'];
    final rows = spec['rows'] ?? spec['data'] ?? spec['items'];
    final count = switch (columns) {
      List list => list.length,
      Map map => map.length,
      _ => 0,
    };
    final cells = count * (1 + (rows is List ? rows.length : 0));
    if (count == 0 || count > 32 || cells > _cells) {
      throw const FormatException();
    }
    return cells;
  }

  void beforeNormalize(Map raw) {
    final target = raw['spec'] is Map ? raw['spec'] as Map : raw;
    final kind = '${target['kind'] ?? target['type'] ?? raw['kind'] ?? raw['type']}'
        .trim()
        .toLowerCase();
    // Reject map-row expansion before the shared normalizer allocates it.
    if (const {'table', 'grid', 'spreadsheet'}.contains(kind)) {
      _checkShape(target);
    }
  }

  void accept(Map spec) {
    if (spec['kind'] != 'table') return;
    final cells = _checkShape(spec);
    final headings = spec['columns'] as List;
    var left = _characters;
    void measure(List row) {
      for (final cell in row.take(headings.length)) {
        // A repeated column key may expand the same long source many times.
        left -= '$cell'.length;
        if (left < 0) throw const FormatException();
      }
    }

    measure(headings);
    for (final row in (spec['rows'] as List).whereType<List>()) {
      measure(row);
    }
    _characters = left;
    _cells -= cells;
  }
}

/// The transport already bounds each message to 32 KiB. Also bound structural
/// complexity and reject invalid numeric controls before building a painter
/// or giving a malformed payload to a typed Flutter control.
Map<String, Object?>? _validatedSpec(String body, _PeerTableBudget tables) {
  var budget = 2048;
  void check(Object? item, int depth) {
    if (depth > 24 ||
        --budget < 0 ||
        item is num && (!item.isFinite || item.abs() > 1e100)) {
      throw const FormatException();
    }
    if (item is List) {
      if (item.length > 512) throw const FormatException();
      for (final child in item) {
        check(child, depth + 1);
      }
    } else if (item is Map) {
      for (final child in item.values) {
        check(child, depth + 1);
      }
    }
  }

  void numeric(Map m, List<String> keys) {
    for (final key in keys) {
      if (m[key] != null && m[key] is! num) throw const FormatException();
    }
  }

  final controls = <String, String>{};
  void validate(Map node) {
    final kind = node['kind'];
    final type = node['type'];
    if (kind == 'answer') {
      final blocks = node['blocks'];
      if (blocks is! List || blocks.length > 64) throw const FormatException();
      for (final block in blocks) {
        if (block is! Map || block['kind'] == 'answer') throw const FormatException();
        validate(block);
      }
    }
    if (kind == 'progress') numeric(node, ['percent']);
    if (type == 'Progress') {
      numeric(node, ['value']);
      final n = node['value'];
      if (n is num && (n < 0 || n > 1)) throw const FormatException();
    }
    if (type == 'DayPicker' && node['days'] != null && node['days'] is! List) {
      throw const FormatException();
    }
    if (const {
      'DayPicker',
      'Checkbox',
      'Select',
      'RadioGroup',
      'Input',
      'Textarea',
      'TimePicker',
      'DatePicker'
    }.contains(type)) {
      final key = '${node['name'] ?? node['id'] ?? type}';
      if (controls.putIfAbsent(key, () => '$type') != type) {
        throw const FormatException();
      }
    }
    if (kind == 'chart' || type == 'Chart') {
      if (node['labels'] != null && node['labels'] is! List) {
        throw const FormatException();
      }
      void points(Object? data) {
        if (data == null) return;
        if (data is! List) throw const FormatException();
        for (final p in data) {
          if (p != null &&
              p is! num &&
              !(p is List &&
                  p.length > 1 &&
                  (p[0] == null || p[0] is num) &&
                  p[1] is num)) {
            throw const FormatException();
          }
        }
      }

      if (node['series'] case final List series) {
        for (final row in series.whereType<Map>()) {
          points(row['data']);
        }
      } else {
        points(node['data']);
      }
    }
    if (node['sliders'] case final List sliders) {
      for (final slider in sliders.whereType<Map>()) {
        numeric(slider, ['min', 'max', 'step', 'value']);
        if (slider['step'] case final num step when step > 0 && step < 1e-100) {
          throw const FormatException();
        }
      }
    }
    if (node['markers'] case final List markers) {
      for (final marker in markers.whereType<Map>()) {
        numeric(marker, ['x', 'y']);
      }
    }
    if (kind == 'function' ||
        kind == 'math-explorer' ||
        kind == 'formula' ||
        kind == 'visual') {
      for (final bounds in [node, node['plot']].whereType<Map>()) {
        numeric(bounds,
            ['xMin', 'xMax', 'yMin', 'yMax', 'xmin', 'xmax', 'ymin', 'ymax']);
        for (final key in ['domain', 'range', 'xRange', 'yRange']) {
          final pair = bounds[key];
          if (pair is Map) numeric(pair, ['min', 'max']);
          if (pair is List && pair.take(2).any((e) => e != null && e is! num)) {
            throw const FormatException();
          }
        }
      }
    }
    if (kind == 'visual') {
      for (final listKey in [
        'curves',
        'functions',
        'points',
        'keyPoints',
        'segments',
        'lines',
        'polygons',
        'circles',
        'vectors',
        'forces',
        'intervals',
        'regions',
        'signs',
        'angles',
        'rightAngles',
        'shade',
        'shaded',
        'integrals',
        'tangents',
      ]) {
        final v = node[listKey];
        if (v is List && v.length > 64) throw const FormatException();
      }
      for (final exprKey in ['expr', 'expression', 'formula', 'fn']) {
        final expr = node[exprKey];
        if (expr is String && expr.length > 512) {
          throw const FormatException();
        }
      }
    }
    if (kind == 'study-steps') {
      final steps = node['steps'];
      if (steps is List && steps.length > 32) {
        throw const FormatException();
      }
    }
    if (node['children'] case final List children) {
      for (final child in children.whereType<Map>()) {
        validate(child);
      }
    }
  }

  try {
    final decoded = jsonDecode(body);
    if (decoded is! Map) return null;
    check(decoded, 0);
    final raw = decoded['root'] ?? decoded;
    if (raw is! Map || (raw['kind'] is! String && raw['type'] is! String)) {
      return null;
    }
    tables.beforeNormalize(raw);
    final spec = normalizeIuiSpec(Map<String, Object?>.from(raw));
    validate(spec);
    tables.accept(spec);
    return spec;
  } catch (_) {
    return null;
  }
}
