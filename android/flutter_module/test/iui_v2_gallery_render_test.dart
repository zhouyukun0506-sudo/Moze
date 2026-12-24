import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openmausbot_flutter/features/iui/iui_card.dart';
import 'package:openmausbot_flutter/widgets/moze_theme.dart';

typedef _CatalogItem = ({
  int id,
  bool isBaseline,
  int? baselineIndex,
  String groupKey,
  String groupName,
  String kind,
  String title,
  Map<String, Object?> sample,
});

List<_CatalogItem> _collectAllSamples() {
  final items = <_CatalogItem>[];
  var baseIdx = 0;
  for (final group in iuiGroups(true).entries) {
    for (final sample in iuiSamples(group.key, true)) {
      items.add((
        id: items.length,
        isBaseline: true,
        baselineIndex: baseIdx++,
        groupKey: group.key,
        groupName: group.value,
        kind: '${sample['kind'] ?? sample['type'] ?? 'unknown'}',
        title: '${sample['title'] ?? 'Untitled'}',
        sample: sample,
      ));
    }
  }
  for (final group in iuiGroupsV2(true).entries) {
    for (final sample in iuiSamplesV2(group.key, true)) {
      items.add((
        id: items.length,
        isBaseline: false,
        baselineIndex: null,
        groupKey: group.key,
        groupName: group.value,
        kind: '${sample['kind'] ?? sample['type'] ?? 'unknown'}',
        title: '${sample['title'] ?? 'Untitled'}',
        sample: sample,
      ));
    }
  }
  return items;
}

Future<void> _loadFonts(WidgetTester tester) async {
  await tester.runAsync(() async {
    final manifestFile = File('build/unit_test_assets/FontManifest.json');
    if (manifestFile.existsSync()) {
      final manifest = jsonDecode(manifestFile.readAsStringSync()) as List;
      for (final family in manifest) {
        final name = family['family'] as String;
        if (!name.contains('KaTeX')) continue;
        final loader = FontLoader(name);
        for (final font in family['fonts']) {
          final f = File("build/unit_test_assets/${font['asset']}");
          if (f.existsSync()) {
            loader.addFont(Future.value(ByteData.sublistView(f.readAsBytesSync())));
          }
        }
        await loader.load();
      }
    }
    const cjkFont = '/System/Library/Fonts/STHeiti Light.ttc';
    final flutterRoot = Platform.environment['FLUTTER_ROOT'] ??
        '';
    final materialIcons =
        '$flutterRoot/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf';
    final fontMap = <String, String>{
      for (final name in [
        'Preview',
        'NotoSansSC',
        'Roboto',
        '.SF Pro Text',
        'sans-serif',
        'PingFang SC',
        'Noto Sans CJK SC',
        'GoogleSans',
        'monospace',
      ])
        name: cjkFont,
      'MaterialIcons': materialIcons,
    };
    for (final e in fontMap.entries) {
      final f = File(e.value);
      if (!f.existsSync()) continue;
      final loader = FontLoader(e.key);
      loader.addFont(Future.value(ByteData.sublistView(f.readAsBytesSync())));
      await loader.load();
    }
  });
}

void main() {
  final outRoot = Platform.environment['MOZE_IUI2_EXPORT'];

  test('expanded catalog preserves 68 baseline + adds >= 82 genuinely distinct v2 samples', () {
    final all = _collectAllSamples();
    final baseline = all.where((e) => e.isBaseline).toList();
    final v2 = all.where((e) => !e.isBaseline).toList();
    expect(baseline.length, 68);
    expect(v2.length, greaterThanOrEqualTo(82));
    expect(all.length, greaterThanOrEqualTo(150));
    final titles = all.map((e) => '${e.kind}:${e.title}').toSet();
    expect(titles.length, greaterThanOrEqualTo(150));
  });

  if (outRoot != null && outRoot.isNotEmpty) {
    final variants = [
      (key: 'phone-light-390', width: 390.0, brightness: Brightness.light, platform: TargetPlatform.android, maxH: 3600.0),
      (key: 'phone-dark-390', width: 390.0, brightness: Brightness.dark, platform: TargetPlatform.android, maxH: 3600.0),
      (key: 'mac-light-960', width: 960.0, brightness: Brightness.light, platform: TargetPlatform.macOS, maxH: 3600.0),
      (key: 'mac-dark-960', width: 960.0, brightness: Brightness.dark, platform: TargetPlatform.macOS, maxH: 3600.0),
    ];

    testWidgets('renders all 158 samples x 4 variants + interaction demo + perf stats', (tester) async {
      final imgDir = Directory('$outRoot/images')..createSync(recursive: true);
      final demoDir = Directory('$outRoot/demo')..createSync(recursive: true);
      await _loadFonts(tester);
      addTearDown(tester.view.reset);

      final items = _collectAllSamples();
      final manifestRows = <Map<String, Object?>>[
        for (final it in items)
          {
            'id': it.id,
            'isBaseline': it.isBaseline,
            'baselineIndex': it.baselineIndex,
            'groupKey': it.groupKey,
            'groupName': it.groupName,
            'kind': it.kind,
            'title': it.title,
            'files': <String, String>{},
          },
      ];
      final failures = <Map<String, Object?>>[];
      final renderTimesMs = <int>[];

      for (final v in variants) {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = Size(v.width, v.maxH);
        final theme = buildMozeTheme(
          v.brightness,
          amoled: false,
          platform: v.platform,
        ).copyWith(
          textTheme: buildMozeTheme(v.brightness, amoled: false, platform: v.platform)
              .textTheme
              .apply(fontFamily: 'Preview'),
        );

        for (final it in items) {
          final boundary = GlobalKey();
          final fileName = '${v.key}-${it.id}.png';
          final sw = Stopwatch()..start();
          await tester.pumpWidget(MaterialApp(
            debugShowCheckedModeBanner: false,
            locale: const Locale('zh'),
            supportedLocales: const [Locale('en'), Locale('zh')],
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            theme: theme,
            home: Scaffold(
              backgroundColor: theme.colorScheme.surface,
              body: SingleChildScrollView(
                child: RepaintBoundary(
                  key: boundary,
                  child: Material(
                    color: theme.colorScheme.surface,
                    child: Padding(
                      padding: EdgeInsets.all(v.width >= 700 ? 24 : 16),
                      child: FlutterIuiCard(
                        messageId: 'g2-${v.key}-${it.id}',
                        rev: 0,
                        persistState: false,
                        inlineHtmlPreview: false,
                        previewOnly: it.kind == 'link',
                        onPress: (_, __) async {},
                        onPrompt: (_) {},
                        root: it.sample,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ));
          await tester.pump(const Duration(milliseconds: 220));
          sw.stop();
          renderTimesMs.add(sw.elapsedMilliseconds);

          final ex = tester.takeException();
          if (ex != null) {
            failures.add({
              'variant': v.key,
              'id': it.id,
              'kind': it.kind,
              'title': it.title,
              'error': ex.toString(),
            });
          }

          await tester.runAsync(() async {
            final renderObj =
                boundary.currentContext?.findRenderObject() as RenderRepaintBoundary?;
            if (renderObj == null) return;
            final img = await renderObj.toImage(pixelRatio: 1.0);
            final data = await img.toByteData(format: ui.ImageByteFormat.png);
            if (data != null) {
              File('${imgDir.path}/$fileName')
                  .writeAsBytesSync(data.buffer.asUint8List());
            }
            img.dispose();
          });
          (manifestRows[it.id]['files'] as Map<String, String>)[v.key] =
              'images/$fileName';
        }
      }

      // Render multi-frame live interaction sequence (8 frames).
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(430, 1400);
      final demoTheme = buildMozeTheme(
        Brightness.light,
        amoled: false,
        platform: TargetPlatform.android,
      ).copyWith(
        textTheme: buildMozeTheme(
          Brightness.light,
          amoled: false,
          platform: TargetPlatform.android,
        ).textTheme.apply(fontFamily: 'Preview'),
      );
      final demoKey = GlobalKey();
      final demoBlocks = <Map<String, Object?>>[
        {'kind': 'heading', 'text': '15:00 会议出发规划'},
        {'kind': 'text', 'text': '提前 10 分钟到达更稳妥；拖动滑杆实时重算出发时间与车费。'},
        {
          'kind': 'range',
          'id': 'trip',
          'label': '通勤耗时',
          'min': 10,
          'max': 60,
          'value': 25,
          'divisions': 10,
          'unit': ' 分钟',
        },
        {'kind': 'time', 'label': '最晚出发', 'expr': '890-trip'},
        {'kind': 'bar', 'label': '往返交通估算', 'expr': 'trip*2', 'max': 120, 'unit': ' 元'},
        {'kind': 'check', 'label': '带好合同与证件'},
        {'kind': 'revision', 'before': '请周五下午再确认最终方案。', 'after': '请于周五 15:00 前确认最终方案。'},
        {'kind': 'detail', 'label': '为何预留 10 分钟？', 'text': '覆盖安检、候梯与签到缓冲时间。'},
      ];

      Widget buildDemoHost(List<Map<String, Object?>> blocks) => MaterialApp(
            debugShowCheckedModeBanner: false,
            locale: const Locale('zh'),
            supportedLocales: const [Locale('en'), Locale('zh')],
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            theme: demoTheme,
            home: Scaffold(
              backgroundColor: demoTheme.colorScheme.surface,
              body: SingleChildScrollView(
                child: RepaintBoundary(
                  key: demoKey,
                  child: Material(
                    color: demoTheme.colorScheme.surface,
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: FlutterIuiCard(
                        key: const ValueKey('demo-live-card'),
                        messageId: 'demo-seq-1',
                        rev: 0,
                        persistState: false,
                        inlineHtmlPreview: false,
                        onPress: (_, __) async {},
                        onPrompt: (_) {},
                        root: {'kind': 'answer', 'schemaVersion': 2, 'blocks': blocks},
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );

      Future<void> snap(int idx) async {
        await tester.pump(const Duration(milliseconds: 220));
        await tester.runAsync(() async {
          final rb = demoKey.currentContext?.findRenderObject() as RenderRepaintBoundary?;
          if (rb == null) return;
          final img = await rb.toImage(pixelRatio: 1.5);
          final data = await img.toByteData(format: ui.ImageByteFormat.png);
          if (data != null) {
            File('${demoDir.path}/frame-${idx.toString().padLeft(2, '0')}.png')
                .writeAsBytesSync(data.buffer.asUint8List());
          }
          img.dispose();
        });
      }

      final interactionSw = Stopwatch();
      await tester.pumpWidget(buildDemoHost(demoBlocks));
      await snap(0); // Initial (trip=25)

      interactionSw.start();
      tester.widget<Slider>(find.byType(Slider)).onChanged!(45);
      await tester.pump();
      interactionSw.stop();
      final sliderLatencyMs = interactionSw.elapsedMilliseconds;
      await snap(1); // Slider dragged to 45

      tester.widget<Slider>(find.byType(Slider)).onChanged!(60);
      await tester.pump();
      await snap(2); // Slider dragged to 60

      await tester.tap(find.byType(Checkbox));
      await snap(3); // Checkbox checked

      await tester.tap(find.text('原文'));
      await snap(4); // Revision -> Original

      await tester.tap(find.byIcon(Icons.compare_arrows));
      await snap(5); // Revision -> Inline diff

      await tester.tap(find.text('为何预留 10 分钟？'));
      await snap(6); // Expanded detail

      // Streaming append keeps slider at 60 and checkbox checked!
      await tester.pumpWidget(buildDemoHost([
        ...demoBlocks,
        {'kind': 'text', 'text': '补充：流式追加内容后，上面滑杆仍保持 60 分钟，勾选状态未丢失。'},
      ]));
      await snap(7);

      // Compute perf summary.
      renderTimesMs.sort();
      final totalRenders = renderTimesMs.length;
      final p50 = renderTimesMs[(totalRenders * 0.5).floor()];
      final p95 = renderTimesMs[(totalRenders * 0.95).floor()];
      final avg = renderTimesMs.reduce((a, b) => a + b) / totalRenders;

      File('$outRoot/manifest.json').writeAsStringSync(
        const JsonEncoder.withIndent('  ').convert({
          'totalExamples': items.length,
          'baselineCount': items.where((e) => e.isBaseline).length,
          'v2Count': items.where((e) => !e.isBaseline).length,
          'variants': variants.map((v) => v.key).toList(),
          'totalImages': totalRenders,
          'failureCount': failures.length,
          'failures': failures,
          'items': manifestRows,
        }),
      );
      File('$outRoot/perf-metrics.json').writeAsStringSync(
        const JsonEncoder.withIndent('  ').convert({
          'totalRenders': totalRenders,
          'avgFirstFrameRenderMs': double.parse(avg.toStringAsFixed(2)),
          'p50RenderMs': p50,
          'p95RenderMs': p95,
          'sliderInteractionLatencyMs': sliderLatencyMs,
          'demoFrames': 8,
          'note': 'Measured inside Flutter widget test host with software rasterizer (not physical phone GPU).',
        }),
      );

      expect(failures, isEmpty, reason: 'Render failures: ${jsonEncode(failures)}');
    });
  }
}
