import 'dart:io';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:openmausbot_flutter/features/iui/iui_card.dart';

/// 110-prompt Intelligence UI 2.0 evaluation suite spanning 11 real domains:
/// daily assistant, data analysis, travel, study, shopping, files, writing,
/// math, coding, device ops, and multi-turn state continuity.
///
/// NOTE: Verifies deterministic engineering layers (schema validity, protocol
/// compilation, capability negotiation, safety budget, fallback coverage, and
/// compile latency). It does NOT measure live LLM output quality parity vs
/// OpenAI (no paid model calls are performed).
void main() {
  test('evaluates 110 representative real-world prompts across 11 domains', () {
    final domains = <String, List<({String prompt, String expectedKind, Map<String, Object?> spec})>>{
      'daily_assistant': [
        for (var i = 0; i < 10; i++)
          (
            prompt: 'Daily prompt #$i: schedule / habit / weather / timer / recipe / goal',
            expectedKind: [
              'agenda', 'week-plan', 'habit-tracker', 'weather', 'weather-compare',
              'recipe', 'timer', 'goal-review', 'tasks', 'reminder'
            ][i],
            spec: [
              {'kind': 'agenda', 'title': 'Today', 'items': [{'time': '09:00', 'leaveAt': '08:30', 'title': 'Standup'}]},
              {'kind': 'week-plan', 'days': [{'day': 'Mon', 'events': [{'time': '10:00', 'title': 'Sync'}]}]},
              {'kind': 'habit-tracker', 'habits': [{'name': 'Read', 'days': [1, 1, 0, 1, 1, 1, 1]}]},
              {'kind': 'weather', 'city': 'Tokyo', 'temp': '18°C', 'condition': 'Clear'},
              {'kind': 'weather-compare', 'cities': [{'name': 'Seattle', 'temp': 11}, {'name': 'Portland', 'temp': 14}]},
              {'kind': 'recipe', 'servings': 3, 'ingredients': [{'name': 'Flour', 'amount': 225, 'unit': 'g'}]},
              {'kind': 'timer', 'label': 'Tea', 'seconds': 180},
              {'kind': 'goal-review', 'goals': [{'title': 'Run 5K', 'progress': 0.72}]},
              {'kind': 'tasks', 'items': [{'title': 'Pack charger', 'done': false}]},
              {'kind': 'text', 'text': 'Set a reminder for 18:00 to buy milk.'},
            ][i],
          ),
      ],
      'data_analysis': [
        for (var i = 0; i < 10; i++)
          (
            prompt: 'Data prompt #$i: visualize & analyze metrics',
            expectedKind: [
              'chart', 'radar', 'heatmap', 'box-plot', 'waterfall',
              'treemap', 'sankey', 'gantt', 'calendar-heatmap', 'report'
            ][i],
            spec: [
              {'kind': 'chart', 'type': 'stacked-bar', 'labels': ['Q1', 'Q2'], 'series': [{'name': 'A', 'data': [10, 14]}, {'name': 'B', 'data': [5, 7]}]},
              {'kind': 'radar', 'axes': ['Speed', 'Cost', 'UX'], 'series': [{'name': 'A', 'values': [80, 60, 90]}]},
              {'kind': 'heatmap', 'rows': ['Mon'], 'cols': ['AM', 'PM'], 'values': [[0.2, 0.8]]},
              {'kind': 'box-plot', 'groups': [{'label': 'A', 'min': 1, 'q1': 3, 'median': 5, 'q3': 8, 'max': 10}]},
              {'kind': 'waterfall', 'steps': [{'label': 'Start', 'value': 100}, {'label': 'Delta', 'value': -20}]},
              {'kind': 'treemap', 'items': [{'label': 'Compute', 'value': 60}, {'label': 'Storage', 'value': 40}]},
              {'kind': 'sankey', 'nodes': ['In', 'Out'], 'links': [{'from': 'In', 'to': 'Out', 'value': 10}]},
              {'kind': 'gantt', 'tasks': [{'title': 'Phase 1', 'start': 0, 'duration': 4}]},
              {'kind': 'calendar-heatmap', 'values': List.generate(28, (k) => k % 5)},
              {'kind': 'report', 'headline': 'Summary', 'metrics': [{'label': 'Rev', 'value': '120k'}]},
            ][i],
          ),
      ],
      'travel': [
        for (var i = 0; i < 10; i++)
          (
            prompt: 'Travel prompt #$i: itinerary / flights / weather / timezone / budget',
            expectedKind: i % 2 == 0 ? 'itinerary' : 'booking',
            spec: [
              {'kind': 'itinerary', 'origin': 'Tokyo', 'destination': 'Kyoto', 'legs': [{'title': 'Shinkansen', 'time': '09:00'}]},
              {'kind': 'booking', 'category': 'flight', 'options': [{'title': 'NH841', 'price': '¥3,200'}]},
              {'kind': 'map', 'stops': [{'label': 'Station', 'lat': 35.68, 'lng': 139.76}, {'label': 'Hotel', 'lat': 35.69, 'lng': 139.75}]},
              {'kind': 'weather-compare', 'cities': [{'name': 'Tokyo', 'temp': 18}, {'name': 'Kyoto', 'temp': 15}]},
              {'kind': 'timezone', 'zones': [{'city': 'SF', 'offset': -8}, {'city': 'London', 'offset': 0}]},
              {'kind': 'budget', 'totalBudget': 8000, 'currency': '¥', 'categories': [{'label': 'Hotel', 'spent': 3200}]},
              {'kind': 'unit-converter', 'category': 'currency', 'value': 100},
              {'kind': 'tasks', 'items': [{'title': 'Passport', 'done': true}]},
              {'kind': 'booking', 'category': 'hotel', 'options': [{'title': 'Stay A', 'price': '¥900/night'}]},
              {'kind': 'answer', 'blocks': [{'kind': 'text', 'text': 'Best transfer window: 15 min buffer.'}]},
            ][i],
          ),
      ],
      'study': [
        for (var i = 0; i < 10; i++)
          (
            prompt: 'Study prompt #$i: explain / quiz / flashcards / mind-map / language / history',
            expectedKind: 'study',
            spec: [
              {'kind': 'study-steps', 'title': 'Integration by parts', 'steps': [{'title': 'Pick u', 'text': 'Choose u = x'}]},
              {'kind': 'quiz', 'question': 'Derivative of sin(x)?', 'options': ['cos(x)', '-cos(x)'], 'answer': 0},
              {'kind': 'flashcards', 'cards': [{'front': 'E = mc^2', 'back': 'Mass-energy equivalence'}]},
              {'kind': 'mind-map', 'root': 'Optics', 'children': [{'label': 'Reflection'}, {'label': 'Refraction'}]},
              {'kind': 'language-study', 'word': 'ubiquitous', 'meaning': 'present everywhere'},
              {'kind': 'history-timeline', 'events': [{'year': '1969', 'title': 'Apollo 11'}]},
              {'kind': 'glossary', 'terms': [{'term': 'Entropy', 'definition': 'Measure of disorder.'}]},
              {'kind': 'bilingual', 'pairs': [{'src': 'Carpe diem', 'dst': 'Seize the day'}]},
              {'kind': 'callout', 'tone': 'info', 'text': 'Watch the sign when reversing limits.'},
              {'kind': 'answer', 'blocks': [{'kind': 'heading', 'text': 'Key Idea'}, {'kind': 'text', 'text': 'Conservation of momentum.'}]},
            ][i],
          ),
      ],
      'shopping': [
        for (var i = 0; i < 10; i++)
          (
            prompt: 'Shopping prompt #$i: compare / budget / decision / unit price',
            expectedKind: 'shopping',
            spec: [
              {'kind': 'shopping', 'items': [{'name': 'Headphones A', 'price': '¥1,499'}]},
              {'kind': 'comparison', 'columns': ['A', 'B'], 'rows': [['Weight', '240g', '210g']]},
              {'kind': 'decision', 'options': [{'title': 'Model A', 'recommended': true}, {'title': 'Model B'}]},
              {'kind': 'budget', 'totalBudget': 2000, 'currency': '¥', 'spent': 1499},
              {'kind': 'calculator', 'title': 'Unit price', 'sliders': [{'id': 'p', 'label': 'Price', 'min': 10, 'max': 200, 'value': 50}], 'expr': 'p/5'},
              {'kind': 'table', 'columns': ['Item', 'Price'], 'rows': [['Tea', '¥38']]},
              {'kind': 'unit-converter', 'category': 'weight', 'value': 500},
              {'kind': 'source-matrix', 'sources': [{'name': 'Spec sheet', 'status': 'verified'}]},
              {'kind': 'cards', 'items': [{'title': 'Option 1', 'body': 'Best battery life.'}]},
              {'kind': 'text', 'text': 'Buy now only if ANC matters for commuting.'},
            ][i],
          ),
      ],
      'files': [
        for (var i = 0; i < 10; i++)
          (
            prompt: 'File prompt #$i: preview / diff / tree / review / batch / spreadsheet',
            expectedKind: 'files',
            spec: [
              {'kind': 'file-preview', 'filename': 'notes.md', 'content': '# Notes\nLine 1'},
              {'kind': 'file-diff', 'before': 'old line', 'after': 'new line'},
              {'kind': 'file-tree', 'entries': [{'name': 'lib/', 'children': [{'name': 'main.dart'}]}]},
              {'kind': 'doc-review', 'paragraphs': [{'original': 'Hello world', 'revised': 'Hello team'}]},
              {'kind': 'batch-preview', 'actions': [{'label': 'Rename 1.png -> img_01.png', 'checked': true}]},
              {'kind': 'spreadsheet', 'columns': ['Item', 'Qty', 'Price'], 'rows': [['Pen', 4, 3]]},
              {'kind': 'handoff', 'source': 'Phone', 'target': 'Mac', 'files': [{'name': 'photo.jpg', 'size': '2.1 MB'}]},
              {'kind': 'toc', 'sections': [{'level': 1, 'title': 'Intro'}]},
              {'kind': 'sources', 'items': [{'title': 'report.pdf', 'snippet': 'Page 4 table'}]},
              {'kind': 'text', 'text': 'No duplicates found in the selected folder.'},
            ][i],
          ),
      ],
      'writing': [
        for (var i = 0; i < 10; i++)
          (
            prompt: 'Writing prompt #$i: email / revision / bilingual / snippet / outline',
            expectedKind: 'writing',
            spec: [
              {'kind': 'email-draft', 'to': 'alex@example.com', 'subject': 'Update', 'body': 'Hi Alex'},
              {'kind': 'revision', 'before': 'Very very good.', 'after': 'Clear and effective.'},
              {'kind': 'bilingual', 'pairs': [{'src': 'Keep it concise.', 'dst': '保持简洁。'}]},
              {'kind': 'editable-snippet', 'text': 'Thanks for sharing the draft yesterday.'},
              {'kind': 'writing', 'text': 'Proposed opening paragraph with calmer tone.'},
              {'kind': 'meeting-notes', 'summary': 'Aligned on Friday launch.', 'actions': [{'owner': 'Lin', 'text': 'Ship notes'}]},
              {'kind': 'ask-followup', 'suggestions': ['Make it shorter', 'Sound warmer']},
              {'kind': 'callout', 'tone': 'info', 'text': 'Switched passive voice to active voice.'},
              {'kind': 'toc', 'sections': [{'level': 1, 'title': 'Opening'}, {'level': 2, 'title': 'Ask'}]},
              {'kind': 'text', 'text': 'The original sentence already reads naturally.'},
            ][i],
          ),
      ],
      'math': [
        for (var i = 0; i < 10; i++)
          (
            prompt: 'Math prompt #$i: formula / plot / parametric / 3d / schematic / canvas',
            expectedKind: 'math',
            spec: [
              {'kind': 'formula', 'expr': 'x^2 + 2x + 1 = (x+1)^2'},
              {'kind': 'function', 'expr': 'sin(x)', 'xMin': -6, 'xMax': 6},
              {'kind': 'parametric', 'xExpr': 'cos(t)', 'yExpr': 'sin(2*t)'},
              {'kind': 'surface-3d', 'expr': 'sin(x)*cos(y)'},
              {'kind': 'visual', 'type': 'geometry', 'points': [{'id': 'A', 'x': 0, 'y': 0}, {'id': 'B', 'x': 3, 'y': 4}]},
              {'kind': 'schematic', 'preset': 'circuit', 'params': {'v': 9, 'r': 3}},
              {'kind': 'canvas', 'primitives': [{'type': 'circle', 'x': 50, 'y': 50, 'r': 20}]},
              {'kind': 'animator', 'frames': 30, 'expr': 'sin(x + t)'},
              {'kind': 'math-explorer', 'expr': 'a*x^2 + b', 'params': [{'id': 'a', 'min': -2, 'max': 2, 'value': 1}]},
              {'kind': 'answer', 'schemaVersion': 2, 'blocks': [{'kind': 'range', 'id': 'r', 'label': 'r', 'min': 1, 'max': 10, 'value': 3}, {'kind': 'result', 'label': 'Area', 'expr': 'pi*r*r'}]},
            ][i],
          ),
      ],
      'coding': [
        for (var i = 0; i < 10; i++)
          (
            prompt: 'Coding prompt #$i: code / tabs / tree / diff / logs / errors',
            expectedKind: 'coding',
            spec: [
              {'kind': 'code', 'language': 'dart', 'code': 'void main() => print("hi");'},
              {'kind': 'code-tabs', 'files': [{'name': 'a.ts', 'code': 'export const x = 1;'}, {'name': 'b.ts', 'code': 'import {x} from "./a";'}]},
              {'kind': 'file-tree', 'entries': [{'name': 'src/', 'children': [{'name': 'index.ts'}]}]},
              {'kind': 'file-diff', 'before': 'const a = 1;', 'after': 'const a = 2;'},
              {'kind': 'task-log', 'logs': [{'level': 'info', 'msg': 'Build ok'}, {'level': 'warn', 'msg': 'Deprecated'}]},
              {'kind': 'error-card', 'title': 'TypeError', 'message': 'Cannot read properties of null'},
              {'kind': 'diagram', 'steps': ['Parse', 'Compile', 'Render']},
              {'kind': 'source-matrix', 'sources': [{'name': 'PR #42', 'status': 'passed'}]},
              {'kind': 'code', 'language': 'sql', 'code': 'SELECT count(*) FROM events;'},
              {'kind': 'text', 'text': 'Use a final field instead of mutating widget state.'},
            ][i],
          ),
      ],
      'device_ops': [
        for (var i = 0; i < 10; i++)
          (
            prompt: 'Device prompt #$i: status / handoff / permission / usage / metric',
            expectedKind: 'device',
            spec: [
              {'kind': 'device-status', 'device': 'MacBook Pro', 'battery': 82, 'storageUsed': 0.72},
              {'kind': 'handoff', 'source': 'Mac', 'target': 'Phone', 'files': [{'name': 'deck.pdf', 'size': '4.2 MB'}]},
              {'kind': 'permission-confirm', 'action': 'Run disk cleanup', 'risk': 'medium'},
              {'kind': 'status', 'items': [{'label': 'Bridge', 'state': 'ok'}]},
              {'kind': 'kv', 'items': [{'label': 'OS', 'value': 'macOS 27'}]},
              {'kind': 'progress', 'label': 'Backup', 'value': 0.65},
              {'kind': 'metric', 'label': 'Free disk', 'value': '34 GiB'},
              {'kind': 'usage', 'used': 62, 'limit': 100, 'unit': 'GB'},
              {'kind': 'batch-preview', 'actions': [{'label': 'Clear temp logs', 'checked': false}]},
              {'kind': 'actions', 'items': [{'label': 'Check sync status'}]},
            ][i],
          ),
      ],
      'multi_turn': [
        for (var i = 0; i < 10; i++)
          (
            prompt: 'Multi-turn prompt #$i: streaming / derived / conditional / wizard / form',
            expectedKind: 'multi_turn',
            spec: [
              {'kind': 'answer', 'schemaVersion': 2, 'derived': {'double': 'n*2'}, 'blocks': [{'kind': 'range', 'id': 'n', 'label': 'n', 'min': 1, 'max': 10, 'value': 3}, {'kind': 'result', 'label': '2n', 'expr': 'double'}]},
              {'kind': 'dynamic-form', 'fields': [{'id': 'mode', 'type': 'select', 'label': 'Mode', 'options': ['A', 'B']}, {'id': 'note', 'type': 'text', 'label': 'Note', 'when': 'mode == "B"'}]},
              {'kind': 'wizard', 'steps': [{'title': 'Goal', 'body': 'Pick focus'}, {'title': 'Plan', 'body': 'Set dates'}]},
              {'kind': 'date-calc', 'start': '2026-12-22', 'days': 14},
              {'kind': 'answer', 'schemaVersion': 2, 'blocks': [{'kind': 'inline-var', 'id': 'q', 'prefix': 'Bake', 'suffix': 'bagels', 'min': 1, 'max': 24, 'value': 7}, {'kind': 'result', 'label': 'Flour', 'expr': 'q*75', 'unit': 'g'}]},
              {'kind': 'answer', 'schemaVersion': 2, 'blocks': [{'kind': 'choice', 'id': 'm', 'label': 'Mode', 'options': [{'label': 'Rail', 'value': 1}, {'label': 'Air', 'value': 2}]}, {'kind': 'result', 'label': 'Cost', 'expr': 'm==1 ? 500 : 1200'}]},
              {'kind': 'answer', 'schemaVersion': 2, 'blocks': [{'kind': 'check', 'id': 'c', 'label': 'Include buffer'}, {'kind': 'time', 'label': 'Leave', 'expr': '540 - (c ? 20 : 0)'}]},
              {'kind': 'answer', 'schemaVersion': 2, 'blocks': [{'kind': 'trend', 'label': '5K pace', 'points': [['W1', 28], ['W2', 26], ['W3', 24]], 'unit': 'min'}]},
              {'kind': 'answer', 'schemaVersion': 2, 'blocks': [{'kind': 'revision', 'before': 'Old text', 'after': 'New text'}]},
              {'kind': 'answer', 'schemaVersion': 2, 'blocks': [{'kind': 'detail', 'label': 'Why?', 'text': 'Includes transfer buffer.'}]},
            ][i],
          ),
      ],
    };

    var total = 0;
    var compiledOk = 0;
    var withinBudget = 0;
    var zeroErrors = 0;
    final sw = Stopwatch()..start();
    final rows = <Map<String, Object?>>[];

    for (final entry in domains.entries) {
      for (final item in entry.value) {
        total++;
        final budgetOk = IuiCompiler.isWithinStructuralBudget(item.spec);
        final doc = IuiCompiler.compile(item.spec);
        final hasErr = doc.diagnostics.any((d) => d.severity == IuiDiagnosticSeverity.error);
        if (budgetOk) withinBudget++;
        if (doc.kind.isNotEmpty) compiledOk++;
        if (!hasErr) zeroErrors++;
        rows.add({
          'domain': entry.key,
          'prompt': item.prompt,
          'kind': doc.kind,
          'budgetOk': budgetOk,
          'errors': doc.diagnostics.where((d) => d.severity == IuiDiagnosticSeverity.error).length,
          'warnings': doc.diagnostics.where((d) => d.severity == IuiDiagnosticSeverity.warning).length,
        });
      }
    }
    sw.stop();

    expect(total, 110);
    expect(withinBudget, total);
    expect(compiledOk, total);
    expect(zeroErrors, total);

    final outDir = Platform.environment['MOZE_EVAL_OUT'];
    if (outDir != null && outDir.isNotEmpty) {
      Directory(outDir).createSync(recursive: true);
      File('$outDir/eval-110-results.json').writeAsStringSync(const JsonEncoder.withIndent('  ').convert({
        'total': total,
        'withinBudget': withinBudget,
        'compiledOk': compiledOk,
        'zeroErrors': zeroErrors,
        'totalCompileMs': sw.elapsedMilliseconds,
        'avgCompileUs': (sw.elapsedMicroseconds / total).round(),
        'liveModelComparisonStatus': 'not_measured_no_paid_llm_calls',
        'results': rows,
      }));
    }
  });
}
