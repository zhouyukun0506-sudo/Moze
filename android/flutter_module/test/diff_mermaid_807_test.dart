import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openmausbot_flutter/widgets/moze_diff_mermaid_widgets.dart';
import 'package:openmausbot_flutter/widgets/moze_image_lightbox.dart';

void main() {
  test('parseUnifiedDiff counts additions, removals, hunks and line numbers', () {
    const sample = '''--- a/foo.dart
+++ b/foo.dart
@@ -10,3 +10,4 @@
 keep() {}
-oldLine();
+newLine();
+extraLine();''';
    final parsed = parseUnifiedDiff(sample);
    expect(parsed.addedCount, 2);
    expect(parsed.removedCount, 1);
    expect(
      parsed.lines.where((l) => l.kind == MozeDiffLineKind.hunk).length,
      1,
    );
    final added =
        parsed.lines.where((l) => l.kind == MozeDiffLineKind.added).toList();
    expect(added.first.newLineNo, 11);
    expect(added.last.newLineNo, 12);
  });

  test('parseMermaidDiagram extracts nodes, edge labels and diagram type', () {
    const diagram = '''flowchart LR
  A["Start"] --> B["Review"]
  B -->|approved| C("Ship")''';
    final parsed = parseMermaidDiagram(diagram);
    expect(parsed.kind, 'Flowchart');
    expect(parsed.nodes['A'], 'Start');
    expect(parsed.nodes['B'], 'Review');
    expect(parsed.nodes['C'], 'Ship');
    expect(parsed.edges.length, 2);
    expect(parsed.edges.last.label, 'approved');
  });

  testWidgets('MozeDiffCodePanel renders split view on wide and unified on narrow',
      (tester) async {
    const sample = '''@@ -1,2 +1,2 @@
-oldValue
+newValue''';
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 720,
            child: MozeDiffCodePanel(code: sample),
          ),
        ),
      ),
    );
    expect(find.text('+1'), findsOneWidget);
    expect(find.text('-1'), findsOneWidget);
    expect(find.text('Unified'), findsOneWidget);

    await tester.tap(find.text('Unified'));
    await tester.pump();
    expect(find.text('Split'), findsOneWidget);
  });

  testWidgets('MozeMermaidPanel renders diagram nodes and toggles source',
      (tester) async {
    const diagram = '''sequenceDiagram
  User->>Server: ask
  Server-->>User: answer''';
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 420,
            child: MozeMermaidPanel(code: diagram),
          ),
        ),
      ),
    );
    expect(find.text('Mermaid · Sequence'), findsOneWidget);
    expect(find.text('─[ask]─▶'), findsOneWidget);

    await tester.tap(find.text('Source'));
    await tester.pump();
    expect(find.text('Diagram'), findsOneWidget);
  });

  testWidgets('MozeImageCropLightbox drags region and emits normalized prompt',
      (tester) async {
    Rect? reportedRect;
    String? reportedSnippet;
    await tester.pumpWidget(
      MaterialApp(
        home: MozeImageCropLightbox(
          imageUrl: 'https://example.invalid/chart.png',
          alt: 'Revenue chart',
          onAskRegion: (rect, snippet) {
            reportedRect = rect;
            reportedSnippet = snippet;
          },
        ),
      ),
    );
    expect(find.text('Ask region'), findsOneWidget);
    await tester.tap(find.text('Ask region'));
    await tester.pump();
    expect(find.text('Drag to select a region'), findsOneWidget);

    await tester.timedDrag(
      find.byType(MozeImageCropLightbox),
      const Offset(120, 80),
      const Duration(milliseconds: 120),
    );
    await tester.pump();
    await tester.tap(find.text('Ask about selected region'));
    await tester.pumpAndSettle();

    expect(reportedRect, isNotNull);
    expect(reportedSnippet, contains('Revenue chart'));
    expect(reportedSnippet, contains('%'));
  });
}
