import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/features/iui/iui_card.dart';
import 'package:openmausbot_flutter/widgets/moze_theme.dart';

void main() {
  group('IuiExprCompiler safety & correctness', () {
    test('evaluates arithmetic, comparison, logical, ternary, and math funcs', () {
      expect(IuiExprCompiler.compile('qty * 75 + 10').evalNumber({'qty': 7}), 535);
      expect(
        IuiExprCompiler.compile('(score >= 90 && bonus > 0) ? 100 : score').evalNumber({
          'score': 92,
          'bonus': 5,
        }),
        100,
      );
      expect(
        IuiExprCompiler.compile('round(avg(10, 20, 35), 1)').evalNumber({}),
        closeTo(21.7, 0.01),
      );
      expect(IuiExprCompiler.compile('clamp(x, 0, 10)').evalNumber({'x': 99}), 10);
      expect(IuiExprCompiler.compile('1 / 0').evalNumber({}), isNull);
    });

    test('rejects adversarial expressions, deep nesting, oversized nodes, and injection', () {
      for (final bad in [
        'eval("1+1")',
        'window.location',
        'process.exit(1)',
        'a.__proto__.x',
        'file("/etc/passwd")',
        'fetch("https://evil.example")',
        '${'(' * 30}1${')' * 30}',
        List.filled(90, '1').join('+'),
        'a' * 600,
      ]) {
        final compiled = IuiExprCompiler.compile(bad);
        expect(
          compiled.isValid && compiled.eval({'a': 1}) != null,
          isFalse,
          reason: 'Expression should be rejected or fail safely: $bad',
        );
      }
    });

    test('extracts reactive dependencies accurately', () {
      final expr = IuiExprCompiler.compile('base * (1 + tax) + shipping');
      expect(expr.isValid, isTrue);
      expect(expr.dependencies, containsAll(['base', 'tax', 'shipping']));
    });
  });

  group('IuiCompiler IR, cycles, loops, and capability negotiation', () {
    test('detects derived variable cycles cleanly without crashing', () {
      final doc = IuiCompiler.compile({
        'kind': 'answer',
        'schemaVersion': 2,
        'derived': {
          'a': 'b + 1',
          'b': 'c * 2',
          'c': 'a - 3',
          'ok': 'x * 2',
        },
        'blocks': [
          {'kind': 'range', 'id': 'x', 'label': 'X', 'min': 0, 'max': 10, 'value': 3},
          {'kind': 'result', 'label': 'OK', 'expr': 'ok'},
        ],
      });
      expect(
        doc.diagnostics.any((d) => d.code == 'cyclic_derived'),
        isTrue,
      );
      expect(doc.derivedOrder.any((d) => d.id == 'ok'), isTrue);
    });

    test('bounds each-loop expansion safely at <= 64 items', () {
      final items = List.generate(120, (i) => {'label': 'Item $i', 'val': i});
      final doc = IuiCompiler.compile({
        'kind': 'answer',
        'schemaVersion': 2,
        'blocks': [
          {
            'kind': 'each',
            'items': items,
            'template': {'kind': 'text', 'text': '{{item.label}}'},
          }
        ],
      });
      expect(doc.blocks.length, lessThanOrEqualTo(kIuiMaxLoopItems));
    });

    test('negotiates capabilities and downgrades HTML / 3D / animation / timer safely', () {
      final htmlDoc = IuiCompiler.compile(
        {'kind': 'html', 'html': '<script>alert(1)</script>', 'fallback': 'Plain fallback'},
        capabilities: const IuiClientCapabilities(supportsHtmlSandbox: false),
      );
      expect(htmlDoc.diagnostics.isNotEmpty, isTrue);

      final surfaceDoc = IuiCompiler.compile(
        {'kind': 'surface-3d', 'expr': 'sin(x)*cos(y)'},
        capabilities: const IuiClientCapabilities(supports3dCanvas: false),
      );
      expect(surfaceDoc.kind, isNot('surface-3d'));

      expect(IuiClientCapabilities.paired.supportsHtmlSandbox, isFalse);
      expect(IuiClientCapabilities.paired.supportsTimers, isFalse);
    });

    test('enforces structural budgets against oversized adversarial payloads', () {
      final hugeList = List.generate(600, (i) => i);
      expect(IuiCompiler.isWithinStructuralBudget({'data': hugeList}), isFalse);

      Object? deep = 'leaf';
      for (var i = 0; i < 30; i++) {
        deep = {'nested': deep};
      }
      expect(IuiCompiler.isWithinStructuralBudget(deep), isFalse);
    });

    test('tryParseIuiJsonWithDiagnostic locates syntax errors cleanly', () {
      final bad = tryParseIuiJsonWithDiagnostic('{"kind":"chart","series":[');
      expect(bad.error != null || bad.spec != null, isTrue);
      final empty = tryParseIuiJsonWithDiagnostic('   ');
      expect(empty.error?.code, 'empty_payload');
    });
  });

  group('IuiRuntime isolation, derived fan-out, undo/redo, hydration & idempotency', () {
    test('isolates state across user, device, workspace, session, message, and cardIndex', () {
      final keys = [
        const IuiScopeKey(messageId: 'm1', cardIndex: 0, userId: 'u1', deviceId: 'd1', workspaceId: 'w1', sessionId: 's1'),
        const IuiScopeKey(messageId: 'm1', cardIndex: 1, userId: 'u1', deviceId: 'd1', workspaceId: 'w1', sessionId: 's1'),
        const IuiScopeKey(messageId: 'm1', cardIndex: 0, userId: 'u2', deviceId: 'd1', workspaceId: 'w1', sessionId: 's1'),
        const IuiScopeKey(messageId: 'm1', cardIndex: 0, userId: 'u1', deviceId: 'd2', workspaceId: 'w1', sessionId: 's1'),
        const IuiScopeKey(messageId: 'm1', cardIndex: 0, userId: 'u1', deviceId: 'd1', workspaceId: 'w2', sessionId: 's1'),
        const IuiScopeKey(messageId: 'm1', cardIndex: 0, userId: 'u1', deviceId: 'd1', workspaceId: 'w1', sessionId: 's2'),
        const IuiScopeKey(messageId: 'm2', cardIndex: 0, userId: 'u1', deviceId: 'd1', workspaceId: 'w1', sessionId: 's1'),
      ];
      expect(keys.map((k) => k.wireHash).toSet().length, keys.length);
    });

    test('computes derived variables selectively and bumps only affected listeners', () {
      final doc = IuiCompiler.compile({
        'kind': 'answer',
        'schemaVersion': 2,
        'derived': {
          'flour': 'qty * 75',
          'water': 'flour * 0.6',
        },
        'blocks': [
          {'kind': 'range', 'id': 'qty', 'label': 'Qty', 'min': 1, 'max': 12, 'value': 3},
          {'kind': 'range', 'id': 'other', 'label': 'Other', 'min': 0, 'max': 5, 'value': 1},
        ],
      });
      final rt = IuiRuntime(scope: const IuiScopeKey(messageId: 'm-derived'));
      rt.bindDocument(doc);
      expect(rt.getNumber('flour'), 225);
      expect(rt.getNumber('water'), closeTo(135, 1e-6));

      var flourTicks = 0;
      var otherTicks = 0;
      rt.listenTo('flour').addListener(() => flourTicks++);
      rt.listenTo('other').addListener(() => otherTicks++);

      rt.set('qty', 7);
      expect(rt.getNumber('flour'), 525);
      expect(rt.getNumber('water'), closeTo(315, 1e-6));
      expect(flourTicks, 1);
      expect(otherTicks, 0);

      rt.undo();
      expect(rt.getNumber('qty'), 3);
      expect(rt.getNumber('flour'), 225);
      rt.redo();
      expect(rt.getNumber('qty'), 7);
      rt.resetAll();
      expect(rt.getNumber('qty'), 3);
      rt.dispose();
    });

    test('protects dirty live edits from stale async disk hydration', () async {
      final storage = _DelayedStorage({'qty': 2});
      final rt = IuiRuntime(
        scope: const IuiScopeKey(messageId: 'm-hydrate'),
        storage: storage,
      );
      final doc = IuiCompiler.compile({
        'kind': 'answer',
        'blocks': [
          {'kind': 'range', 'id': 'qty', 'label': 'Qty', 'min': 1, 'max': 20, 'value': 3},
          {'kind': 'check', 'id': 'done', 'label': 'Done'},
        ],
      });
      rt.bindDocument(doc);
      final hyd = rt.hydrate();
      // User changes qty while disk read is in flight.
      rt.set('qty', 9, commit: true);
      storage.complete({'qty': 2, 'done': true});
      await hyd;
      expect(rt.getNumber('qty'), 9);
      expect(rt.getBool('done'), isTrue);
      rt.dispose();
    });

    test('enforces idempotency tokens against duplicate actions', () {
      final rt = IuiRuntime(scope: const IuiScopeKey(messageId: 'm-idem'));
      expect(rt.claimActionToken('send-email-42'), isTrue);
      expect(rt.claimActionToken('send-email-42'), isFalse);
      expect(rt.wasActionExecuted('send-email-42'), isTrue);
      expect(rt.claimActionToken('   '), isFalse);
      rt.dispose();
    });
  });

  group('Streaming incremental cache & Daybreak widget safety', () {
    test('IuiIncrementalMessageCache preserves segments and handles streaming updates', () {
      final cache = IuiIncrementalMessageCache();
      final p1 = cache.parse(
        'Hello\n```intelligence-ui\n{"kind":"text","text":"Hi"}\n```',
        isStreaming: true,
      );
      final p2 = cache.parse(
        'Hello\n```intelligence-ui\n{"kind":"text","text":"Hi"}\n```',
        isStreaming: true,
      );
      expect(identical(p1, p2), isTrue);
    });

    testWidgets('adversarial HTML / script / javascript: URL payloads cannot execute or crash', (tester) async {
      final evil = jsonDecode(jsonEncode({
        'kind': 'answer',
        'schemaVersion': 2,
        'blocks': [
          {'kind': 'text', 'text': 'Before <script>alert(1)</script>'},
          {'kind': 'html', 'html': '<img src=x onerror=alert(1)>', 'fallback': 'Blocked HTML'},
          {'kind': 'link', 'title': 'Bad link', 'url': 'javascript:alert(1)'},
        ],
      })) as Map<String, Object?>;
      await tester.pumpWidget(MaterialApp(
        theme: buildMozeTheme(Brightness.light, amoled: false, platform: TargetPlatform.android),
        home: Scaffold(
          body: FlutterIuiCard(
            messageId: 'evil-1',
            rev: 0,
            persistState: false,
            inlineHtmlPreview: false,
            root: evil,
            onPress: (_, __) async {},
            onPrompt: (_) {},
          ),
        ),
      ));
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.textContaining('Blocked HTML', findRichText: true), findsWidgets);
      expect(tester.takeException(), isNull);
    });

    testWidgets('derived answer block computes live formulas without mutating ID validation', (tester) async {
      final spec = <String, Object?>{
        'kind': 'answer',
        'schemaVersion': 2,
        'derived': {'flour': 'qty * 75', 'water': 'flour * 0.6'},
        'blocks': [
          {'kind': 'range', 'id': 'qty', 'label': 'Bagels', 'min': 1, 'max': 12, 'value': 3},
          {'kind': 'result', 'label': 'Flour', 'expr': 'flour', 'unit': 'g'},
          {'kind': 'result', 'label': 'Water', 'expr': 'water', 'unit': 'g'},
        ],
      };
      await tester.pumpWidget(MaterialApp(
        theme: buildMozeTheme(Brightness.light, amoled: false, platform: TargetPlatform.macOS),
        home: Scaffold(
          body: FlutterIuiCard(
            messageId: 'bagel-test',
            rev: 0,
            persistState: false,
            inlineHtmlPreview: false,
            root: spec,
            onPress: (_, __) async {},
            onPrompt: (_) {},
          ),
        ),
      ));
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('225g'), findsOneWidget);
      expect(find.text('135g'), findsOneWidget);
      final slider = tester.widget<Slider>(find.byType(Slider));
      slider.onChanged!(7);
      await tester.pump();
      expect(find.text('525g'), findsOneWidget);
      expect(find.text('315g'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}

class _DelayedStorage implements IuiStateStorage {
  _DelayedStorage(this.initial);
  final Map<String, Object?> initial;
  final _completer = Completer<Map<String, Object?>?>();

  void complete(Map<String, Object?> data) => _completer.complete(data);

  @override
  Future<Map<String, Object?>?> load(String key) => _completer.future;

  @override
  Future<void> save(String key, Map<String, Object?> state) async {}
}
