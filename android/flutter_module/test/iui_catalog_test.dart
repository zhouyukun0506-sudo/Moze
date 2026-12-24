import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/features/iui/iui_card.dart';
import 'package:openmausbot_flutter/widgets/moze_theme.dart';

void main() {
  final target = Platform.environment['MOZE_IUI_EXPORT'];
  test('catalog spans canonical native formats in both languages', () {
    for (final zh in [true, false]) {
      final all = iuiGroups(zh).keys.expand((g) => iuiSamples(g, zh)).toList();
      expect(
          all.map((v) => v['kind']).toSet(),
          containsAll(
              'answer actions form quiz flashcards calculator formula math-explorer function visual cards comparison dashboard chart table tasks accordion diagram code weather finance sports shopping restaurant agenda itinerary decision budget study-steps file-diff follow-up sources html gallery map status kv progress metric usage link writing text'
                  .split(' ')));
      expect(iuiSamples('all', zh), all);
      expect(
          all
              .where((s) => s['kind'] == 'answer')
              .expand((s) => s['blocks'] as List)
              .map((b) => b['kind'])
              .toSet(),
          containsAll(
              'text heading guide choice range result time bar check revision detail trend sketch visual chart function diagram table'
                  .split(' ')));
      expect(
          all.every((v) => v['widgetId'] == null && v['title'] != null), true);
    }
  });
  for (final w in [370, 740]) {
    testWidgets('native catalog at $w', (tester) async {
      if (target != null) {
        await tester.runAsync(() async {
          final manifest = jsonDecode(
              File('build/unit_test_assets/FontManifest.json')
                  .readAsStringSync()) as List;
          for (final family in manifest) {
            final name = family['family'] as String;
            if (!name.contains('KaTeX')) continue;
            final loader = FontLoader(name);
            for (final font in family['fonts']) {
              loader.addFont(Future.value(ByteData.sublistView(
                  File("build/unit_test_assets/${font['asset']}")
                      .readAsBytesSync())));
            }
            await loader.load();
          }
          for (final e in {
            for (final name in [
              'Preview',
              'NotoSansSC',
              'Roboto',
              '.SF Pro Text',
              'sans-serif',
              'PingFang SC',
              'Noto Sans CJK SC',
              'GoogleSans',
              'monospace'
            ])
              name: '/System/Library/Fonts/STHeiti Light.ttc',
            'MaterialIcons':
                '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf'
          }.entries) {
            final loader = FontLoader(e.key);
            loader.addFont(Future.value(
                ByteData.sublistView(File(e.value).readAsBytesSync())));
            await loader.load();
          }
        });
      }
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(w.toDouble(), 3200);
      addTearDown(tester.view.reset);
      final theme = buildMozeTheme(
          w == 370 ? Brightness.light : Brightness.dark,
          amoled: false,
          platform: w == 370 ? TargetPlatform.android : TargetPlatform.macOS);
      final rows = <Map<String, Object?>>[];
      for (final group in iuiGroups(true).entries) {
        for (final sample in iuiSamples(group.key, true)) {
          final boundary = GlobalKey();
          final index = rows.length;
          final name = '$w-$index.png';
          rows.add({
            'name': name,
            'group': group.value,
            'kind': sample['kind'] ?? sample['type'],
            'title': sample['title']
          });
          await tester.pumpWidget(MaterialApp(
              debugShowCheckedModeBanner: false,
              locale: const Locale('zh'),
              supportedLocales: const [Locale('en'), Locale('zh')],
              localizationsDelegates: GlobalMaterialLocalizations.delegates,
              theme: target == null
                  ? theme
                  : theme.copyWith(
                      textTheme: theme.textTheme.apply(fontFamily: 'Preview')),
              home: Scaffold(
                  body: SingleChildScrollView(
                      child: RepaintBoundary(
                          key: boundary,
                          child: Material(
                              color: theme.colorScheme.surface,
                              child: Padding(
                                  padding: const EdgeInsets.all(20),
                                  child: FlutterIuiCard(
                                      messageId: 'demo-$index',
                                      rev: 0,
                                      persistState: false,
                                      inlineHtmlPreview: false,
                                      previewOnly: sample['kind'] == 'link',
                                      onPress: (_, __) async {},
                                      onPrompt: (_) {},
                                      root: sample))))))));
          await tester.pump(const Duration(milliseconds: 400));
          expect(tester.takeException(), isNull, reason: name);
          if (target != null) {
            await tester.runAsync(() async {
              final img = await (boundary.currentContext!.findRenderObject()!
                      as RenderRepaintBoundary)
                  .toImage(pixelRatio: 1.5);
              final data = await img.toByteData(format: ui.ImageByteFormat.png);
              File('$target/$name')
                  .writeAsBytesSync(data!.buffer.asUint8List());
              img.dispose();
            });
          }
        }
      }
      if (target != null) {
        File('$target/$w.json').writeAsStringSync(jsonEncode(rows));
      }
    });
  }
}
